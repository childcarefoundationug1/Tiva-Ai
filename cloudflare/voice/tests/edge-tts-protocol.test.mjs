import test from "node:test";
import assert from "node:assert/strict";

import {
  generateSecMsGec,
  createConnectionId,
  escapeSsml,
  buildSsml,
  buildSpeechConfig,
  buildProtocolMessage,
  parseProtocolText,
  extractAudioFrame,
} from "../edge-tts-protocol.mjs";

test("Sec-MS-GEC v2 matches the verified reference vector", async () => {
  const expected =
    "3575017BE6BA2CA8-B3BA8420B435DDB0C48BFDAE783DEA42F2B361F94D0D625A231155D76B5CE4D2";

  assert.equal(
    await generateSecMsGec(1786536000000),
    expected,
  );
});

test("connection ID is 32 uppercase hexadecimal characters", () => {
  const id = createConnectionId();

  assert.match(id, /^[A-F0-9]{32}$/);
});

test("SSML escaping protects XML special characters", () => {
  assert.equal(
    escapeSsml(`TIVA & "AI" <assistant>`),
    "TIVA &amp; &quot;AI&quot; &lt;assistant&gt;",
  );
});

test("SSML uses the required TIVA voice and natural statement prosody", () => {
  const ssml = buildSsml("Hello TIVA");

  assert.equal(
    ssml,
    '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="en-US">' +
    '<voice name="en-US-AriaNeural"><prosody rate="-8%" pitch="-1%">Hello TIVA</prosody></voice></speak>',
  );
  assert.throws(
    () => buildSsml("Hello", "unsupported-voice"),
    /Unsupported TIVA voice/,
  );
});

test("SSML gives questions and exclamations their approved pitch", () => {
  assert.match(buildSsml("How are you?"), /pitch="\+3%"/);
  assert.match(buildSsml("That is wonderful!"), /pitch="\+2%"/);
  assert.match(buildSsml("Hello & welcome?"), /Hello &amp; welcome\?/);
  assert.match(buildSsml("Hello & welcome?"), /rate="-8%"/);
});

test("SSML rejects empty speech", () => {
  assert.throws(() => buildSsml("  "), /must not be empty/);
});

test("speech config requests MP3 and word-boundary metadata", () => {
  const config = JSON.parse(buildSpeechConfig());

  assert.equal(
    config.context.synthesis.audio.outputFormat,
    "audio-24khz-48kbitrate-mono-mp3",
  );

  assert.equal(
    config.context.synthesis.audio.metadataoptions.wordBoundaryEnabled,
    true,
  );
});

test("protocol messages and headers parse correctly", () => {
  const message = buildProtocolMessage(
    {
      "Content-Type": "application/ssml+xml",
      Path: "ssml",
    },
    "<speak>Hello</speak>",
  );

  const parsed = parseProtocolText(message);

  assert.equal(parsed.headers["content-type"], "application/ssml+xml");
  assert.equal(parsed.headers.path, "ssml");
  assert.equal(parsed.body, "<speak>Hello</speak>");
});

test("protocol parser accepts LF-only separators", () => {
  const parsed = parseProtocolText(
    "Path:audio.metadata\nContent-Type:application/json\n\n{}",
  );

  assert.equal(parsed.headers.path, "audio.metadata");
  assert.equal(parsed.body, "{}");
});

test("binary audio frames separate headers from audio payload", () => {
  const header = new TextEncoder().encode("Path:audio");
  const audio = new Uint8Array([1, 2, 3, 4]);
  const frame = new Uint8Array(2 + header.length + audio.length);

  new DataView(frame.buffer).setUint16(0, header.length, false);
  frame.set(header, 2);
  frame.set(audio, 2 + header.length);

  const parsed = extractAudioFrame(frame);

  assert.equal(parsed.header, "Path:audio");
  assert.deepEqual([...parsed.audio], [1, 2, 3, 4]);
});

test("binary parser rejects malformed frames", () => {
  assert.throws(
    () => extractAudioFrame(new Uint8Array([0])),
    /Invalid Edge TTS binary frame/,
  );

  assert.throws(
    () => extractAudioFrame(new Uint8Array([0, 10, 1])),
    /Invalid Edge TTS frame header length/,
  );
});
