import test from "node:test";
import assert from "node:assert/strict";
import { TivaVoiceSession } from "../durable-session.mjs";
import { VoiceSessionCore, unpackDownlinkFrame } from "../session-core.mjs";

function makeStorage() {
  const values = new Map();

  return {
    values,

    async get(key) {
      return values.get(key);
    },

    async put(key, value) {
      values.set(key, value);
    },

    async delete(key) {
      return values.delete(key);
    },

    async transaction(callback) {
      return callback(this);
    },
  };
}

function makeState() {
  return { storage: makeStorage() };
}

test("Durable Object rejects WebSocket connections without a ticket", async () => {
  const session = new TivaVoiceSession(makeState(), {});
  const response = await session.fetch(new Request(
    "https://internal/v1/voice/connect/123e4567-e89b-42d3-a456-426614174000",
    {
      headers: { Upgrade: "websocket" },
    },
  ));

  assert.equal(response.status, 401);
});

test("Durable Object rejects ordinary HTTP requests to the WebSocket route", async () => {
  const session = new TivaVoiceSession(makeState(), {});
  const response = await session.fetch(new Request(
    "https://internal/v1/voice/connect/123e4567-e89b-42d3-a456-426614174000",
  ));

  assert.equal(response.status, 426);
});

test("Durable Object rejects malformed session paths", async () => {
  const session = new TivaVoiceSession(makeState(), {});
  const response = await session.fetch(new Request(
    "https://internal/v1/voice/connect/not-a-session",
    {
      headers: {
        Upgrade: "websocket",
        Authorization: "Bearer " + "A".repeat(43),
      },
    },
  ));

  assert.equal(response.status, 400);
});

test("Durable Object rejects malformed bearer tickets", async () => {
  const session = new TivaVoiceSession(makeState(), {});
  const response = await session.fetch(new Request(
    "https://internal/v1/voice/connect/123e4567-e89b-42d3-a456-426614174000",
    {
      headers: {
        Upgrade: "websocket",
        Authorization: "Bearer invalid",
      },
    },
  ));

  assert.equal(response.status, 401);
});


function makePipelineSession({ aiRun, agent, synthesize } = {}) {
  const sent = [];

  const socket = {
    readyState: 1,
    send(value) {
      sent.push(value);
    },
    close() {
      this.readyState = 3;
    },
  };

  const session = new TivaVoiceSession(
    makeState(),
    {
      AI: {
        run: aiRun || (async () => ({ text: "Hello there." })),
      },
    },
    {
      agent: agent || (async (_input, _uid, _env, { onText }) => {
        await onText("Hello there.");
        return { text: "Hello there." };
      }),

      synthesize: synthesize || (async (_text, { onAudio, onMetadata }) => {
        await onMetadata({
          Metadata: [{
            Type: "WordBoundary",
            Data: {
              Offset: 1000000,
              text: { Text: "Hello" },
            },
          }],
        });

        await onAudio(new Uint8Array([1, 2, 3, 4]));
      }),
    },
  );

  session.socket = socket;
  session.firebaseUid = "firebase-user-123";
  session.sessionId = "123e4567-e89b-42d3-a456-426614174000";
  session.core = new VoiceSessionCore({
    sessionId: session.sessionId,
    systemPrompt: "TIVA voice test",
  });
  session.core.start();

  return { session, sent, socket };
}

function readJsonMessages(sent) {
  return sent
    .filter(value => typeof value === "string")
    .map(value => JSON.parse(value));
}

test("voice pipeline transcribes, streams TIVA speech and completes playback", async () => {
  let agentCalls = 0;
  let aiModel = null;
  let synthesisText = null;

  const { session, sent } = makePipelineSession({
    aiRun: async (model, input) => {
      aiModel = model;
      assert.equal(input.task, "transcribe");
      assert.equal(input.language, "en");
      assert.equal(typeof input.audio, "string");

      return { text: "What is the weather?" };
    },

    agent: async (input, uid, env, { onText }) => {
      agentCalls++;
      assert.equal(uid, "firebase-user-123");
      assert.equal(env, session.env);
      assert.equal(input.messages.at(-1).content, "What is the weather?");
      await onText("Hello there.");
      return { text: "Hello there." };
    },

    synthesize: async (text, { onAudio, onMetadata, signal }) => {
      synthesisText = text;
      assert.equal(signal.aborted, false);

      await onMetadata({
        Metadata: [{
          Type: "WordBoundary",
          Data: {
            Offset: 1000000,
            text: { Text: "Hello" },
          },
        }],
      });

      await onAudio(new Uint8Array([1, 2, 3, 4]));
    },
  });

  await session.transcribeAndRespond(new Uint8Array([0, 0, 0, 0]));

  assert.ok(session.generationTask, "TIVA generation should run asynchronously");

  await session.generationTask;

  assert.equal(aiModel, "@cf/openai/whisper-large-v3-turbo");
  assert.equal(agentCalls, 1);
  assert.equal(synthesisText, "Hello there.");

  const messages = readJsonMessages(sent);

  assert.ok(messages.some(message =>
    message.type === "transcript.final" &&
    message.text === "What is the weather?"
  ));

  assert.ok(messages.some(message => message.type === "response.started"));

  assert.ok(messages.some(message =>
    message.type === "sentence.audio.ready"
  ));

  const finished = messages.find(message =>
    message.type === "response.finished"
  );

  assert.ok(finished);
  assert.equal(finished.voice, "en-US-AriaNeural");

  const binaryFrames = sent.filter(value =>
    typeof value !== "string"
  );

  assert.equal(binaryFrames.length, 2);

  const audioFrame = unpackDownlinkFrame(binaryFrames[0]);
  const finalFrame = unpackDownlinkFrame(binaryFrames[1]);

  assert.deepEqual(
    Array.from(audioFrame.payload),
    [1, 2, 3, 4],
  );

  assert.equal(audioFrame.sentenceIndex, 0);
  assert.equal(audioFrame.flags, 0);

  assert.equal(finalFrame.sentenceIndex, 0);
  assert.equal(finalFrame.flags, 1);
  assert.equal(finalFrame.payload.byteLength, 0);
  assert.equal(finalFrame.chunkSeq, audioFrame.chunkSeq + 1);

  const responseId = finished.responseId;

  const sentenceText = messages.find(message =>
    message.type === "sentence.text"
  );

  assert.ok(sentenceText, "TIVA should send sentence text before audio");
  assert.equal(sentenceText.responseId, responseId);
  assert.equal(sentenceText.sentenceIndex, 0);
  assert.equal(sentenceText.text, "Hello there.");

  const sentenceTextIndex = sent.findIndex(value =>
    typeof value === "string" &&
    JSON.parse(value).type === "sentence.text"
  );

  const firstAudioIndex = sent.findIndex(value =>
    typeof value !== "string"
  );

  assert.ok(sentenceTextIndex >= 0);
  assert.ok(
    firstAudioIndex > sentenceTextIndex,
    "Sentence text must arrive before its audio"
  );

  assert.equal(session.core.state, "PAL_SPEAKING");

  await session.handleControlMessage({
    type: "playback.progress",
    responseId,
    sentenceIndex: 0,
    elapsedMs: 1000,
  });

  assert.deepEqual(
    session.core.active.sentences[0].words,
    [{ text: "Hello", offset_ms: 100 }],
  );

  await session.handleControlMessage({
    type: "playback.finished",
    responseId,
  });

  assert.equal(session.core.active, null);
  assert.equal(session.core.state, "LISTENING");

  assert.ok(readJsonMessages(sent).some(message =>
    message.type === "response.completed"
  ));
});

test("voice pipeline runs three concurrent synthesis jobs without reordering sentence indexes", async () => {
  let synthesisCalls = 0;
  let releaseFirstSynthesis;

  let resolveAgentFinished;
  const agentFinished = new Promise(resolve => {
    resolveAgentFinished = resolve;
  });

  let resolveFirstSynthesisStarted;
  const firstSynthesisStarted = new Promise(resolve => {
    resolveFirstSynthesisStarted = resolve;
  });

  let resolveSecondSynthesisCompleted;
  const secondSynthesisCompleted = new Promise(resolve => {
    resolveSecondSynthesisCompleted = resolve;
  });

  let resolveThirdSynthesisCompleted;
  const thirdSynthesisCompleted = new Promise(resolve => {
    resolveThirdSynthesisCompleted = resolve;
  });

  const firstSynthesisGate = new Promise(resolve => {
    releaseFirstSynthesis = resolve;
  });

  const { session, sent } = makePipelineSession({
    agent: async (_input, _uid, _env, { onText }) => {
      await onText("First sentence. ");
      await onText("Second sentence. ");
      await onText("Third sentence.");
      resolveAgentFinished();
      return {
        text: "First sentence. Second sentence. Third sentence.",
      };
    },

    synthesize: async (_text, { onAudio }) => {
      const call = ++synthesisCalls;

      if (call === 1) {
        resolveFirstSynthesisStarted();
        await firstSynthesisGate;
      }

      await onAudio(new Uint8Array([call, 2, 3, 4]));

      if (call === 2) resolveSecondSynthesisCompleted();
      if (call === 3) resolveThirdSynthesisCompleted();
    },
  });

  await session.transcribeAndRespond(
    new Uint8Array([0, 0, 0, 0]),
  );

  assert.ok(session.generationTask);
  await firstSynthesisStarted;
  await agentFinished;
  await Promise.all([
    secondSynthesisCompleted,
    thirdSynthesisCompleted,
  ]);

  assert.equal(
    session.core.active.text,
    "First sentence. Second sentence. Third sentence.",
    "All text segments should be processed while TTS is running",
  );

  assert.equal(
    synthesisCalls,
    3,
    "The second and third TTS jobs should complete while the first remains blocked",
  );

  const messagesBeforeRelease = readJsonMessages(sent);
  const sentenceMessages = messagesBeforeRelease.filter(message =>
    message.type === "sentence.text"
  );

  assert.deepEqual(
    sentenceMessages.map(message => message.sentenceIndex),
    [0, 1, 2],
    "Sentence indexes must remain in generation order",
  );

  assert.deepEqual(
    sentenceMessages.map(message => message.text),
    ["First sentence.", "Second sentence.", "Third sentence."],
  );

  assert.equal(
    messagesBeforeRelease.some(message =>
      message.type === "response.finished"
    ),
    false,
    "The response must not finish while the first synthesis is still running",
  );

  releaseFirstSynthesis();
  await session.generationTask;

  const finished = readJsonMessages(sent).find(message =>
    message.type === "response.finished"
  );

  assert.ok(finished, "TIVA should finish after all three synthesis jobs complete");
  assert.equal(finished.sentences, 3);
});

test("voice pipeline cancels speech synthesis when the user interrupts", async () => {
  let synthesisStarted;

  const started = new Promise(resolve => {
    synthesisStarted = resolve;
  });

  const { session, sent } = makePipelineSession({
    agent: async (_input, _uid, _env, { onText }) => {
      await onText("This response should be interrupted.");
      return { text: "This response should be interrupted." };
    },

    synthesize: async (_text, { signal, onAudio }) => {
      await onAudio(new Uint8Array([1, 2, 3]));
      synthesisStarted();

      await new Promise((resolve, reject) => {
        if (signal.aborted) {
          const error = new Error("Synthesis aborted");
          error.name = "AbortError";
          reject(error);
          return;
        }

        signal.addEventListener("abort", () => {
          const error = new Error("Synthesis aborted");
          error.name = "AbortError";
          reject(error);
        }, { once: true });
      });
    },
  });

  await session.transcribeAndRespond(new Uint8Array([0, 0, 0, 0]));

  await started;

  const responseId = session.core.active.id;

  assert.ok(session.generationController);
  assert.equal(session.generationController.signal.aborted, false);

  await session.interruptResponse("user_speech", null);

  assert.equal(session.generationController, null);
  assert.equal(session.core.active, null);
  assert.equal(session.core.state, "LISTENING");

  assert.ok(readJsonMessages(sent).some(message =>
    message.type === "response.cancelled" &&
    message.responseId === responseId
  ));
});

test("voice pipeline recovers safely when Whisper transcription fails", async () => {
  const { session, sent } = makePipelineSession({
    aiRun: async () => {
      throw new Error("Private provider failure");
    },

    agent: async () => {
      assert.fail("TIVA agent must not run after transcription fails.");
    },
  });

  session.core.transition("USER_SPEAKING", "test_speech");
  session.core.transition("THINKING", "test_speech_ended");

  await session.transcribeAndRespond(new Uint8Array([0, 0, 0, 0]));

  assert.equal(session.core.state, "LISTENING");
  assert.equal(session.core.active, null);

  assert.ok(readJsonMessages(sent).some(message =>
    message.type === "response.error"
  ));
});


test("Android speech.started enters USER_SPEAKING without duplicating notifications", async () => {
  const { session, sent } = makePipelineSession();

  await session.handleControlMessage({ type: "speech.started" });

  assert.equal(session.core.state, "USER_SPEAKING");

  await session.handleControlMessage({ type: "speech.started" });

  assert.equal(session.core.state, "USER_SPEAKING");

  const messages = readJsonMessages(sent);
  assert.equal(
    messages.filter(message => message.type === "input.speech.started").length,
    1,
  );
});

test("Android transcript.submit enters TIVA's existing response pipeline", async () => {
  let receivedText = null;

  const { session, sent } = makePipelineSession({
    agent: async (input, _uid, _env, { onText }) => {
      receivedText = input.messages.at(-1).content;
      await onText("I heard you clearly.");
      return { text: "I heard you clearly." };
    },
  });

  await session.handleControlMessage({
    type: "transcript.submit",
    text: "Explain artificial intelligence.",
  });

  if (session.generationTask) {
    await session.generationTask;
  }

  assert.equal(receivedText, "Explain artificial intelligence.");
  assert.ok(readJsonMessages(sent).some(message =>
    message.type === "input.speech.ended" &&
    message.reason === "android_speech_recognition"
  ));
  assert.ok(readJsonMessages(sent).some(message =>
    message.type === "transcript.final" &&
    message.text === "Explain artificial intelligence."
  ));
  assert.ok(readJsonMessages(sent).some(message =>
    message.type === "response.started"
  ));
});

test("Android speech.started pauses active playback only once", async () => {
  const { session, sent } = makePipelineSession();

  await session.processTranscript("Tell me something interesting.");

  if (session.generationTask) {
    await session.generationTask;
  }

  assert.ok(session.core.active, "Expected an active TIVA response.");

  const responseId = session.core.active.id;

  await session.handleControlMessage({ type: "speech.started" });

  assert.equal(session.core.state, "USER_PAUSED");
  assert.equal(session.pausedResponseId, responseId);

  await session.handleControlMessage({ type: "speech.started" });

  assert.equal(session.core.state, "USER_PAUSED");

  const pauseMessages = readJsonMessages(sent).filter(message =>
    message.type === "playback.pause" &&
    message.responseId === responseId
  );

  assert.equal(pauseMessages.length, 1);

  session.clearPauseAckWaiter();
});
