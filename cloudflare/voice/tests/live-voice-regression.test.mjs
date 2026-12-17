import test from "node:test";
import assert from "node:assert/strict";
import { VoiceActivityDetector } from "../audio-processing.mjs";
import { TivaVoiceSession } from "../durable-session.mjs";
import { VoiceSessionCore } from "../session-core.mjs";

function pcm(samples, amplitude = 0) {
  const bytes = new Uint8Array(samples * 2);
  const view = new DataView(bytes.buffer);
  for (let i = 0; i < samples; i++) view.setInt16(i * 2, amplitude, true);
  return bytes;
}

function makeSession(transcript) {
  const sent = [];
  let agentCalls = 0;
  const session = new TivaVoiceSession(
    { storage: {} },
    { AI: { run: async () => ({ text: transcript }) } },
    {
      agent: async (_input, _uid, _env, { onText }) => {
        agentCalls++;
        await onText("A new answer.");
        return { text: "A new answer." };
      },
      synthesize: async (_text, { onAudio }) => {
        await onAudio(new Uint8Array([1, 2, 3, 4]));
      },
    },
  );
  session.socket = { readyState: 1, send: value => sent.push(value) };
  session.core = new VoiceSessionCore({ sessionId: "pause-resume-test" });
  session.core.start();
  session.core.beginUserTurn("Explain the topic.");
  const response = session.core.startResponse();
  const index = session.core.addSentence(response.id, "First sentence. Second sentence.");
  session.core.markAudioSent(response.id, index);
  return { session, sent, response, getAgentCalls: () => agentCalls };
}

const jsonEvents = sent => sent.filter(x => typeof x === "string").map(x => JSON.parse(x));

test("VAD does not accumulate separate sub-threshold noise fragments", () => {
  const vad = new VoiceActivityDetector({ speechStartMs: 120, prerollMs: 0 });
  assert.equal(vad.process(pcm(320, 1000)).type, "speech_pending");
  assert.equal(vad.process(pcm(320, 0)).type, "silence");
  assert.equal(vad.speechMs, 0);
  assert.equal(vad.pendingSpeech.length, 0);
  for (let i = 0; i < 5; i++) {
    assert.equal(vad.process(pcm(320, 1000)).type, "speech_pending");
  }
  assert.equal(vad.process(pcm(320, 1000)).type, "speech_start");
});

test("Wait pauses active playback without cancelling the response", async () => {
  const { session, sent, response, getAgentCalls } = makeSession("Wait");
  await session.handleSpeechStart({ rms: 1200 });
  await session.handleControlMessage({
    type: "playback.pause.ack",
    responseId: response.id,
    sentenceIndex: 0,
    elapsedMs: 420,
  });
  await session.transcribeAndRespond(pcm(320));
  assert.equal(session.core.active.id, response.id);
  assert.equal(session.core.state, "USER_PAUSED");
  assert.ok(jsonEvents(sent).some(x => x.type === "playback.pause"));
  assert.equal(getAgentCalls(), 0);
});

test("Continue resumes the same response without generating a new answer", async () => {
  const { session, sent, response, getAgentCalls } = makeSession("Continue");
  await session.handleSpeechStart({ rms: 1200 });
  await session.handleControlMessage({
    type: "playback.pause.ack",
    responseId: response.id,
    sentenceIndex: 0,
    elapsedMs: 420,
  });
  await session.transcribeAndRespond(pcm(320));
  assert.equal(session.core.active.id, response.id);
  assert.equal(session.core.state, "PAL_SPEAKING");
  const events = jsonEvents(sent);
  assert.ok(events.some(x => x.type === "playback.resume" && x.responseId === response.id));
  assert.equal(events.some(x => x.type === "response.started"), false);
  assert.equal(getAgentCalls(), 0);
});

test("Continue waits for the client pause acknowledgement and preserves its position", async () => {
  const { session, sent, response, getAgentCalls } = makeSession("Continue");

  await session.handleSpeechStart({ rms: 1200 });
  const transcription = session.transcribeAndRespond(pcm(320));

  await new Promise(resolve => setTimeout(resolve, 0));

  assert.equal(session.core.state, "USER_PAUSED");
  assert.equal(jsonEvents(sent).some(x => x.type === "playback.resume"), false);

  await session.handleControlMessage({
    type: "playback.pause.ack",
    responseId: response.id,
    sentenceIndex: 0,
    elapsedMs: 735,
  });

  await transcription;

  assert.equal(session.core.active.id, response.id);
  assert.deepEqual(session.core.active.played, {
    sentence_idx: 0,
    sentence_played_ms: 735,
  });
  assert.equal(session.core.state, "PAL_SPEAKING");
  assert.equal(getAgentCalls(), 0);
});

test("Continue preserves playback position when interruption occurs between sentences", async () => {
  const { session, sent, response, getAgentCalls } = makeSession("Continue");

  const secondIndex = session.core.addSentence(
    response.id,
    "Second sentence.",
  );
  session.core.markAudioSent(response.id, secondIndex);

  await session.handleSpeechStart({ rms: 1200 });

  await session.handleControlMessage({
    type: "playback.pause.ack",
    responseId: response.id,
    sentenceIndex: 0,
    elapsedMs: 1800,
  });

  await session.transcribeAndRespond(pcm(320));

  assert.equal(session.core.active.id, response.id);
  assert.deepEqual(session.core.active.played, {
    sentence_idx: 0,
    sentence_played_ms: 1800,
  });
  assert.equal(session.core.active.sentences.length, 2);
  assert.equal(session.core.state, "PAL_SPEAKING");
  assert.equal(
    jsonEvents(sent).some(event => event.type === "playback.resume"),
    true,
  );
  assert.equal(getAgentCalls(), 0);
});

test("a different instruction cancels the paused answer and starts a new turn", async () => {
  const { session, sent, response, getAgentCalls } = makeSession("Explain more simply");
  await session.handleSpeechStart({ rms: 1200 });
  await session.handleControlMessage({
    type: "playback.pause.ack",
    responseId: response.id,
    sentenceIndex: 0,
    elapsedMs: 420,
  });
  await session.transcribeAndRespond(pcm(320));
  await session.generationTask;
  assert.notEqual(session.core.active?.id, response.id);
  assert.ok(jsonEvents(sent).some(x => x.type === "response.cancelled"));
  assert.ok(jsonEvents(sent).some(x => x.type === "response.started"));
  assert.equal(getAgentCalls(), 1);
});

test("active responses reset VAD and normal VAD resumes after playback completion", async () => {
  const { session, response } = makeSession("Wait");

  const vad = new VoiceActivityDetector();
  vad.process(pcm(320, 1000));

  assert.equal(vad.speechMs, 20);
  assert.equal(vad.pendingSpeech.length, 1);

  let resetCalls = 0;
  let processCalls = 0;

  const originalReset = vad.reset.bind(vad);
  const originalProcess = vad.process.bind(vad);

  vad.reset = () => {
    resetCalls++;
    return originalReset();
  };

  vad.process = (...args) => {
    processCalls++;
    return originalProcess(...args);
  };

  session.vad = vad;

  function audioFrame(sequence) {
    const frame = new Uint8Array(10 + 640);
    const view = new DataView(frame.buffer);

    view.setUint8(0, 1);
    view.setUint8(1, 0x01);
    view.setUint32(2, sequence, false);
    view.setUint32(6, sequence * 20, false);

    // Supply actual speech-level PCM instead of a silent zero-filled frame.
    for (let offset = 10; offset < frame.length; offset += 2) {
      view.setInt16(offset, 1000, true);
    }

    return frame;
  }

  // A response is already active in this fixture.
  await session.handleSocketMessage({
    data: audioFrame(1),
  });

  assert.equal(resetCalls, 1);
  assert.equal(processCalls, 0);
  assert.equal(vad.speechMs, 0);
  assert.equal(vad.pendingSpeech.length, 0);
  assert.equal(vad.preroll.length, 0);
  assert.equal(vad.speaking, false);

  // Simulate the actual completed-playback lifecycle.
  response.finishedSending = true;
  response.playbackFinished = true;

  assert.equal(session.core.complete(response.id), true);
  assert.equal(session.core.active, null);

  // The next microphone frame must be processed normally.
  await session.handleSocketMessage({
    data: audioFrame(2),
  });

  assert.equal(resetCalls, 1);
  assert.equal(processCalls, 1);
  assert.equal(vad.speechMs, 20);
});
