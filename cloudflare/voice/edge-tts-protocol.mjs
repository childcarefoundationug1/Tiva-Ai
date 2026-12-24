const TRUSTED_CLIENT_TOKEN = "6A5AA1D4EAFF4E9FB37E23D68491D6F4";

const PREFIX_WORDS = [
  0x79706f43, 0x68676972, 0x43282074, 0x694d2029,
  0x736f7263, 0x2074666f, 0x70726f43, 0x7461726f,
  0x2e6e6f69, 0x6c6c4120, 0x67697220, 0x20737468,
  0x65736572, 0x64657672, 0x0000002e,
];

const PREFIX_LENGTH = 57;
const WINDOWS_EPOCH_SECONDS = 11644473600;

function rol16(value) {
  return ((value << 16) | (value >>> 16)) >>> 0;
}

function toWords(bytes) {
  const padded = new Uint8Array(Math.ceil(bytes.length / 8) * 8);
  padded.set(bytes);
  const view = new DataView(padded.buffer);

  return Array.from(
    { length: padded.length / 4 },
    (_, i) => view.getUint32(i * 4, true),
  );
}

function cs64WordSwap(words, a, b) {
  let acc = 0;
  let last = 0;

  for (let i = 0; i < words.length; i += 2) {
    const x = words[i];
    const y = words[i + 1];

    let t = rol16(
      (Math.imul(rol16(x), 0xef0569fb) + Math.imul(x, a)) >>> 0,
    );

    let q = Math.imul(t, 0x76f50f34) >>> 0;
    acc = (acc + Math.imul(rol16(q), 0xc3efea97) + q) >>> 0;

    t = rol16(
      (Math.imul(rol16(y), 0xc31713db) + Math.imul(y, b)) >>> 0,
    );

    q = Math.imul(t, 0x1881ce3c) >>> 0;
    last = (Math.imul(rol16(q), 0x35bd1ec9) + q) >>> 0;
    acc = (acc + last) >>> 0;
  }

  return [last, acc];
}

function cs64Reversible(words, a, b) {
  let state = 0;
  let acc = 0;

  for (let i = 0; i < words.length; i += 2) {
    state = Math.imul(state + words[i], a) >>> 0;

    for (const constant of [
      0xcf98b111,
      0x87085b9f,
      0x12ceb96d,
      0x257e1d83,
    ]) {
      state = Math.imul(rol16(state), constant) >>> 0;
    }

    let t = Math.imul(words[i + 1] + state, b) >>> 0;
    t = Math.imul(rol16(t), 0xa27416f5) >>> 0;
    t = rol16(Math.imul(rol16(t), 0xd38396ff) >>> 0);

    acc = (acc + state) >>> 0;
    state = Math.imul(
      rol16(Math.imul(t, 0x7c932b89) >>> 0),
      0xbfa49f69,
    ) >>> 0;

    acc = (acc + state) >>> 0;
  }

  return [state, acc];
}

function toHex(bytes) {
  return Array.from(
    bytes,
    byte => byte.toString(16).padStart(2, "0"),
  ).join("").toUpperCase();
}

export async function generateSecMsGec(now = Date.now()) {
  let ticks = Math.floor(now / 1000) + WINDOWS_EPOCH_SECONDS;
  ticks -= ticks % 300;
  ticks *= 10_000_000;

  const suffix = new TextEncoder().encode(
    `${ticks}${TRUSTED_CLIENT_TOKEN}`,
  );

  const data = new Uint8Array(PREFIX_LENGTH + suffix.length);
  const view = new DataView(data.buffer);

  PREFIX_WORDS.forEach((word, index) => {
    view.setUint32(index * 4, word, true);
  });

  data.set(suffix, PREFIX_LENGTH);

  const digest = new Uint8Array(
    await crypto.subtle.digest("SHA-256", data),
  );

  const words = toWords(data);
  const digestWords = toWords(digest);

  const a = (digestWords[0] | 1) >>> 0;
  const b = (digestWords[1] | 1) >>> 0;

  const [s0, s1] = cs64WordSwap(words, a, b);
  const [r0, r1] = cs64Reversible(words, a, b);

  const cs64 = new DataView(new ArrayBuffer(8));
  cs64.setUint32(0, s0 ^ r0, true);
  cs64.setUint32(4, s1 ^ r1, true);

  return `${toHex(new Uint8Array(cs64.buffer))}-${toHex(digest)}`;
}

export function createConnectionId() {
  const bytes = crypto.getRandomValues(new Uint8Array(16));

  return Array.from(
    bytes,
    byte => byte.toString(16).padStart(2, "0"),
  ).join("").toUpperCase();
}

export function escapeSsml(text) {
  return String(text)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

export function buildSsml(text, voice = "en-US-AriaNeural") {
  if (typeof text !== "string" || !text.trim()) {
    throw new TypeError("Speech text must not be empty.");
  }

  if (voice !== "en-US-AriaNeural") {
    throw new TypeError("Unsupported TIVA voice.");
  }

  const spokenText = text.trim();
  const pitch = spokenText.endsWith("?")
    ? "+3%"
    : spokenText.endsWith("!")
      ? "+2%"
      : "-1%";

  return (
    `<speak version="1.0" ` +
    `xmlns="http://www.w3.org/2001/10/synthesis" ` +
    `xml:lang="en-US">` +
    `<voice name="${voice}">` +
    `<prosody rate="-8%" pitch="${pitch}">` +
    `${escapeSsml(spokenText)}` +
    `</prosody></voice></speak>`
  );
}

export function buildSpeechConfig() {
  return JSON.stringify({
    context: {
      synthesis: {
        audio: {
          metadataoptions: {
            sentenceBoundaryEnabled: false,
            wordBoundaryEnabled: true,
          },
          outputFormat: "audio-24khz-48kbitrate-mono-mp3",
        },
      },
    },
  });
}

export function buildProtocolMessage(headers, body) {
  const lines = Object.entries(headers)
    .map(([key, value]) => `${key}: ${value}`)
    .join("\r\n");

  return `${lines}\r\n\r\n${body}`;
}

export function parseProtocolText(message) {
  const separator = message.indexOf("\r\n\r\n");
  const alternateSeparator = message.indexOf("\n\n");
  const splitAt = separator >= 0 ? separator : alternateSeparator;

  if (splitAt < 0) {
    return { headers: {}, body: message };
  }

  const headerText = message.slice(0, splitAt);
  const body = message.slice(
    splitAt + (separator >= 0 ? 4 : 2),
  );

  const headers = {};

  for (const line of headerText.split(/\r?\n/)) {
    const index = line.indexOf(":");
    if (index < 0) continue;

    headers[line.slice(0, index).trim().toLowerCase()] =
      line.slice(index + 1).trim();
  }

  return { headers, body };
}

export function extractAudioFrame(frame) {
  const bytes = frame instanceof Uint8Array
    ? frame
    : new Uint8Array(frame);

  if (bytes.byteLength < 2) {
    throw new TypeError("Invalid Edge TTS binary frame.");
  }

  const headerLength = new DataView(
    bytes.buffer,
    bytes.byteOffset,
    bytes.byteLength,
  ).getUint16(0, false);

  if (headerLength > bytes.byteLength - 2) {
    throw new TypeError("Invalid Edge TTS frame header length.");
  }

  const header = new TextDecoder().decode(
    bytes.subarray(2, 2 + headerLength),
  );

  return {
    header,
    audio: bytes.slice(2 + headerLength),
  };
}
