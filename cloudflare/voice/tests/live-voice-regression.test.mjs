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
