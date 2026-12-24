import test from "node:test";
import assert from "node:assert/strict";

import {
  VoiceSessionCore,
  SentenceSegmenter,
  VOICE_STATES,
  unpackUplinkFrame,
  packDownlinkFrame,
  unpackDownlinkFrame,
  SENTENCE_FINAL,
  RESPONSE_FINAL,
} from "../session-core.mjs";

test("uplink PCM16 frame round-trips its header and payload", () => {
  const bytes = new Uint8Array(14);
  const view = new DataView(bytes.buffer);

  view.setUint8(0, 1);
  view.setUint8(1, 1);
  view.setUint32(2, 123, false);
  view.setUint32(6, 456, false);
  bytes.set([1, 2, 3, 4], 10);

  const result = unpackUplinkFrame(bytes);

  assert.equal(result.frameSeq, 123);
  assert.equal(result.captureMs, 456);
  assert.deepEqual([...result.pcm], [1, 2, 3, 4]);
});

test("uplink rejects invalid version, type and incomplete PCM samples", () => {
  assert.throws(
    () => unpackUplinkFrame(new Uint8Array(11)),
    /too short|complete samples/,
  );

  const invalid = new Uint8Array(12);
  invalid[0] = 2;
  invalid[1] = 1;

  assert.throws(() => unpackUplinkFrame(invalid), /Unsupported/);
});

test("downlink audio framing preserves PAL binary protocol", () => {
  const payload = new Uint8Array([10, 20, 30]);

  const frame = packDownlinkFrame({
    responseId: 7,
    sentenceIndex: 2,
    chunkSeq: 11,
    flags: SENTENCE_FINAL | RESPONSE_FINAL,
    payload,
  });

  const decoded = unpackDownlinkFrame(frame);

  assert.equal(decoded.responseId, 7);
  assert.equal(decoded.sentenceIndex, 2);
  assert.equal(decoded.chunkSeq, 11);
  assert.equal(decoded.flags, 3);
  assert.deepEqual([...decoded.payload], [10, 20, 30]);
});

test("downlink rejects malformed frames", () => {
  assert.throws(
    () => unpackDownlinkFrame(new Uint8Array(5)),
    /too short/,
  );

  assert.throws(
    () => packDownlinkFrame({
      responseId: -1,
      sentenceIndex: 0,
      chunkSeq: 0,
    }),
    /non-negative/,
  );
});

test("sentence segmenter emits complete sentences and flushes remainder", () => {
  const segmenter = new SentenceSegmenter();

  assert.deepEqual(
    segmenter.feed("Hello TIVA. How are"),
    ["Hello TIVA."],
  );

  assert.deepEqual(
    segmenter.feed(" you?"),
    ["How are you?"],
  );

  assert.deepEqual(segmenter.flush(), []);
});

test("sentence segmenter preserves unfinished final text", () => {
  const segmenter = new SentenceSegmenter();

  segmenter.feed("This is unfinished");

  assert.deepEqual(segmenter.flush(), ["This is unfinished"]);
});

test("sentence segmenter splits long unpunctuated text at word boundaries", () => {
  const segmenter = new SentenceSegmenter(10);
  const words = Array.from({ length: 25 }, (_, index) => `word${index + 1}`);
  const chunks = segmenter.feed(words.join(" "));

  assert.equal(chunks.length, 2);
  assert.equal(chunks[0].split(/\s+/).length, 10);
  assert.equal(chunks[1].split(/\s+/).length, 10);
  assert.equal(segmenter.flush().join(" ").split(/\s+/).length, 5);
});

test("sentence segmenter prefers natural punctuation near its word limit", () => {
  const segmenter = new SentenceSegmenter(10);
  const chunks = segmenter.feed(
    "one two three four five six seven eight nine ten, " +
    "eleven twelve thirteen fourteen fifteen sixteen seventeen",
  );

  assert.equal(chunks.length, 1);
  assert.match(chunks[0], /ten,$/);
  assert.equal(chunks[0].split(/\s+/).length, 10);
  assert.equal(segmenter.flush()[0].startsWith("eleven"), true);
});

test("session starts and rejects invalid state transitions", () => {
  const session = new VoiceSessionCore({ sessionId: "test-session" });

  assert.equal(session.state, VOICE_STATES.IDLE);
  assert.equal(session.transition(VOICE_STATES.PAL_SPEAKING), false);

  session.start();

  assert.equal(session.state, VOICE_STATES.LISTENING);
});

test("typed input builds messages using TIVA chat conversation roles", () => {
  const session = new VoiceSessionCore({
    sessionId: "test-session",
    systemPrompt: "TIVA system instructions",
  });

  session.start();

  const turn = session.beginUserTurn("Hello TIVA");

  assert.equal(turn.turnId, 1);
  assert.equal(turn.messages[0].role, "system");
  assert.equal(turn.messages[1].role, "user");
  assert.equal(turn.messages[1].content, "Hello TIVA");
});

test("interruption retains only words confirmed as played", () => {
  const session = new VoiceSessionCore({ sessionId: "test-session" });

  session.start();
  session.beginUserTurn("Explain this.");
  const response = session.startResponse();

  session.appendText(response.id, "The answer is one two three four.");

  const sentenceIndex = session.addSentence(
    response.id,
    "The answer is one two three four.",
  );

  for (const [index, word] of [
    "The", "answer", "is", "one", "two", "three", "four",
  ].entries()) {
    session.addWordMetadata(response.id, sentenceIndex, {
      text: word,
      offset_ms: index * 300,
    });
  }

  session.markAudioSent(response.id, sentenceIndex);
  session.updatePlayback(response.id, sentenceIndex, 650);

  const cancelled = session.cancelActive("barge_in");

  assert.equal(cancelled.spokenText, "The answer is…");
  assert.equal(
    session.history.at(-1).content,
    "The answer is…",
  );
});

test("interruption before any confirmed playback removes assistant history", () => {
  const session = new VoiceSessionCore({ sessionId: "test-session" });

  session.start();
  session.beginUserTurn("Hello");
  const response = session.startResponse();

  session.appendText(response.id, "An answer not yet heard.");

  session.addSentence(response.id, "An answer not yet heard.");

  const cancelled = session.cancelActive("barge_in");

  assert.equal(cancelled.spokenText, "");
  assert.equal(session.history.some(x => x.role === "assistant"), false);
});

test("completed response requires final audio sending", () => {
  const session = new VoiceSessionCore({ sessionId: "test-session" });

  session.start();
  session.beginUserTurn("Hello");

  const response = session.startResponse();
  session.addSentence(response.id, "Hello.");
  session.markAudioSent(response.id, 0);

  assert.equal(session.complete(response.id), false);

  session.markFinishedSending(response.id);

  // Sending audio is not proof that Android played it.
  assert.equal(session.complete(response.id), false);

  assert.equal(session.markPlaybackFinished(response.id), true);
  assert.equal(session.complete(response.id), true);
  assert.equal(session.active, null);
  assert.equal(session.state, VOICE_STATES.LISTENING);
});

test("duplicate client control sequence numbers are rejected", () => {
  const session = new VoiceSessionCore({ sessionId: "test-session" });

  assert.equal(session.acceptClientSequence(1), true);
  assert.equal(session.acceptClientSequence(1), false);
  assert.equal(session.acceptClientSequence(2), true);
});

test("muting and closing the session are idempotent", () => {
  const session = new VoiceSessionCore({ sessionId: "test-session" });

  session.start();

  assert.equal(session.setMuted(true), true);
  assert.equal(session.setMuted(false), false);

  session.close();

  assert.equal(session.closed, true);
  assert.equal(session.state, VOICE_STATES.SESSION_ENDED);
  assert.equal(session.close(), null);
});
