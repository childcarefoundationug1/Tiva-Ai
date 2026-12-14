import test from "node:test";
import assert from "node:assert/strict";

import {
  calculateRms,
  pcm16ToWav,
  bytesToBase64,
  VoiceActivityDetector,
  VOICE_SAMPLE_RATE,
} from "../audio-processing.mjs";

function pcm(samples, amplitude = 0) {
  const output = new Uint8Array(samples * 2);
  const view = new DataView(output.buffer);

  for (let index = 0; index < samples; index++) {
    view.setInt16(index * 2, amplitude, true);
  }

  return output;
}

test("calculates PCM16 RMS", () => {
  assert.equal(calculateRms(pcm(320, 500)), 500);
  assert.equal(calculateRms(pcm(320, 0)), 0);
});

test("rejects malformed PCM16", () => {
  assert.throws(() => calculateRms(new Uint8Array([1])));
});

test("creates a valid mono 16kHz WAV header", () => {
  const source = pcm(320, 100);
  const wav = pcm16ToWav(source);
  const view = new DataView(wav.buffer);

  assert.equal(
    new TextDecoder().decode(wav.slice(0, 4)),
    "RIFF",
  );

  assert.equal(
    new TextDecoder().decode(wav.slice(8, 12)),
    "WAVE",
  );

  assert.equal(view.getUint16(22, true), 1);
  assert.equal(view.getUint32(24, true), VOICE_SAMPLE_RATE);
  assert.equal(view.getUint16(34, true), 16);
  assert.equal(view.getUint32(40, true), source.byteLength);
  assert.deepEqual(wav.slice(44), source);
});

test("encodes binary audio as base64", () => {
  const source = new Uint8Array([1, 2, 3, 4]);

  assert.equal(bytesToBase64(source), "AQIDBA==");
});

test("detects speech after the configured start threshold", () => {
  const vad = new VoiceActivityDetector();

  for (let index = 0; index < 5; index++) {
    assert.equal(
      vad.process(pcm(320, 1000)).type,
      "speech_pending",
    );
  }

  const result = vad.process(pcm(320, 1000));

  assert.equal(result.type, "speech_start");
  assert.ok(result.audio.length >= 6);
});

test("ends speech after sustained silence", () => {
  const vad = new VoiceActivityDetector();

  for (let index = 0; index < 6; index++) {
    const result = vad.process(pcm(320, 1000));

    if (index === 5) {
      assert.equal(result.type, "speech_start");
    } else {
      assert.equal(result.type, "speech_pending");
    }
  }

  // A 500 ms natural pause must not end the user's turn.
  for (let index = 0; index < 25; index++) {
    assert.equal(vad.process(pcm(320, 0)).type, "speech");
  }

  // The endpoint is 850 ms: 42 frames are insufficient.
  for (let index = 0; index < 17; index++) {
    assert.equal(vad.process(pcm(320, 0)).type, "speech");
  }

  const result = vad.process(pcm(320, 0));

  assert.equal(result.type, "speech_end");
  assert.equal(result.reason, "silence");
  assert.ok(result.audio.length > 0);
});

test("limits excessively long utterances", () => {
  const vad = new VoiceActivityDetector({
    maximumUtteranceMs: 160,
    speechStartMs: 40,
    prerollMs: 0,
  });

  assert.equal(vad.process(pcm(320, 1000)).type, "speech_pending");
  assert.equal(vad.process(pcm(320, 1000)).type, "speech_start");

  let result;

  for (let index = 0; index < 6; index++) {
    result = vad.process(pcm(320, 1000));
  }

  assert.equal(result.type, "speech_end");
  assert.equal(result.reason, "maximum_duration");
});


test("resets after finishing an utterance", () => {
  const vad = new VoiceActivityDetector({
    speechStartMs: 20,
    prerollMs: 0,
  });

  const result = vad.process(pcm(320, 1000));

  assert.equal(result.type, "speech_start");

  const finished = vad.finish();

  assert.equal(finished.type, "speech_end");
  assert.equal(vad.speaking, false);
  assert.equal(vad.frames.length, 0);
});
