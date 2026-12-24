export const VOICE_VERSION = 1;

export const UP_AUDIO = 0x01;
export const DOWN_AUDIO = 0x81;

export const SENTENCE_FINAL = 1;
export const RESPONSE_FINAL = 2;

const UP_HEADER_BYTES = 10;
const DOWN_HEADER_BYTES = 13;

const STATES = Object.freeze({
  IDLE: "IDLE",
  LISTENING: "LISTENING",
  USER_SPEAKING: "USER_SPEAKING",
  USER_PAUSED: "USER_PAUSED",
  THINKING: "THINKING",
  GENERATING_SPEECH: "GENERATING_SPEECH",
  PAL_SPEAKING: "PAL_SPEAKING",
  INTERRUPTED: "INTERRUPTED",
  RECOVERING: "RECOVERING",
  SESSION_ENDED: "SESSION_ENDED",
});

const TRANSITIONS = {
  IDLE: ["LISTENING"],
  LISTENING: ["USER_SPEAKING", "THINKING"],
  USER_SPEAKING: ["USER_PAUSED", "THINKING"],
  USER_PAUSED: [
    "USER_SPEAKING",
    "THINKING",
    "LISTENING",
    "GENERATING_SPEECH",
    "PAL_SPEAKING",
  ],
  THINKING: [
    "GENERATING_SPEECH",
    "LISTENING",
    "USER_PAUSED",
    "USER_SPEAKING",
    "INTERRUPTED",
  ],
  GENERATING_SPEECH: ["PAL_SPEAKING", "LISTENING", "INTERRUPTED", "USER_PAUSED"],
  PAL_SPEAKING: ["LISTENING", "INTERRUPTED", "USER_PAUSED"],
  INTERRUPTED: ["USER_SPEAKING", "LISTENING"],
  RECOVERING: ["LISTENING"],
  SESSION_ENDED: [],
};

function asBytes(value) {
  if (value instanceof Uint8Array) return value;
  if (value instanceof ArrayBuffer) return new Uint8Array(value);

  if (ArrayBuffer.isView(value)) {
    return new Uint8Array(
      value.buffer,
      value.byteOffset,
      value.byteLength,
    );
  }

  throw new TypeError("Audio frame must be binary.");
}

export function unpackUplinkFrame(value) {
  const bytes = asBytes(value);

  if (bytes.byteLength < UP_HEADER_BYTES + 2) {
    throw new TypeError("Uplink audio frame is too short.");
  }

  const view = new DataView(
    bytes.buffer,
    bytes.byteOffset,
    bytes.byteLength,
  );

  const version = view.getUint8(0);
  const type = view.getUint8(1);

  if (version !== VOICE_VERSION || type !== UP_AUDIO) {
    throw new TypeError("Unsupported uplink audio frame.");
  }

  const pcm = bytes.slice(UP_HEADER_BYTES);

  if (pcm.byteLength % 2 !== 0) {
    throw new TypeError("PCM16 audio must contain complete samples.");
  }

  return {
    frameSeq: view.getUint32(2, false),
    captureMs: view.getUint32(6, false),
    pcm,
  };
}

export function packDownlinkFrame({
  responseId,
  sentenceIndex,
  chunkSeq,
  flags = 0,
  payload = new Uint8Array(),
}) {
  for (const [name, value] of Object.entries({
    responseId,
    sentenceIndex,
    chunkSeq,
    flags,
  })) {
    if (!Number.isInteger(value) || value < 0) {
      throw new TypeError(`${name} must be a non-negative integer.`);
    }
  }

  if (responseId > 0xffffffff ||
      sentenceIndex > 0xffff ||
      chunkSeq > 0xffffffff ||
      flags > 0xff) {
    throw new RangeError("Downlink header value is out of range.");
  }

  const audio = asBytes(payload);
  const output = new Uint8Array(DOWN_HEADER_BYTES + audio.byteLength);
  const view = new DataView(output.buffer);

  view.setUint8(0, VOICE_VERSION);
  view.setUint8(1, DOWN_AUDIO);
  view.setUint32(2, responseId, false);
  view.setUint16(6, sentenceIndex, false);
  view.setUint32(8, chunkSeq, false);
  view.setUint8(12, flags);
  output.set(audio, DOWN_HEADER_BYTES);

  return output;
}

export function unpackDownlinkFrame(value) {
  const bytes = asBytes(value);

  if (bytes.byteLength < DOWN_HEADER_BYTES) {
    throw new TypeError("Downlink audio frame is too short.");
  }

  const view = new DataView(
    bytes.buffer,
    bytes.byteOffset,
    bytes.byteLength,
  );

  if (
    view.getUint8(0) !== VOICE_VERSION ||
    view.getUint8(1) !== DOWN_AUDIO
  ) {
    throw new TypeError("Unsupported downlink audio frame.");
  }

  return {
    responseId: view.getUint32(2, false),
    sentenceIndex: view.getUint16(6, false),
    chunkSeq: view.getUint32(8, false),
    flags: view.getUint8(12),
    payload: bytes.slice(DOWN_HEADER_BYTES),
  };
}

export class SentenceSegmenter {
  constructor(maxWords = 26) {
    if (!Number.isInteger(maxWords) || maxWords < 1) {
      throw new TypeError("maxWords must be a positive integer.");
    }

    this.maxWords = maxWords;
    this.buffer = "";
  }

  feed(delta) {
    if (typeof delta !== "string") {
      throw new TypeError("Text delta must be a string.");
    }

    this.buffer += delta;
    return this.#extract(false);
  }

  flush() {
    return this.#extract(true);
  }

  #extract(final) {
    const output = [];

    while (this.buffer) {
      const match = /([.!?…]+["')\]]*)(\s+|$)/.exec(this.buffer);
      const newline = this.buffer.indexOf("\n");

      if (!match && newline < 0) break;

      if (newline >= 0 && (!match || newline < match.index + match[0].length)) {
        const sentence = this.buffer.slice(0, newline).trim();
        this.buffer = this.buffer.slice(newline + 1);
        if (sentence) output.push(sentence);
        continue;
      }

      const end = match.index + match[1].length;
      const sentence = this.buffer.slice(0, end).trim();

      const abbreviations = [
        "dr.", "mr.", "mrs.", "ms.", "e.g.", "i.e.", "vs.", "etc.",
      ];

      if (abbreviations.some(x => sentence.toLowerCase().endsWith(x))) {
        break;
      }

      this.buffer = this.buffer.slice(match.index + match[0].length);

      if (sentence) output.push(sentence);
    }

    while (this.buffer.trim().split(/\s+/).length > this.maxWords) {
      const words = [...this.buffer.matchAll(/\S+/g)];
      const target = words[this.maxWords - 1];

      if (!target) break;

      const targetEnd = target.index + target[0].length;
      const minimumPreferredWords = Math.max(
        8,
        Math.floor(this.maxWords * 0.65),
      );

      const preferredStart = words[minimumPreferredWords - 1];
      const preferredBoundary = preferredStart
        ? preferredStart.index
        : 0;

      const punctuationMatches = [
        ...this.buffer.slice(preferredBoundary, targetEnd)
          .matchAll(/[,;:](?=\s)/g),
      ];

      let boundary = -1;

      if (punctuationMatches.length) {
        const last = punctuationMatches.at(-1);
        boundary = preferredBoundary + last.index;
      } else {
        boundary = targetEnd;
      }

      const chunk = this.buffer.slice(0, boundary + 1).trim();
      this.buffer = this.buffer.slice(boundary + 1).trimStart();

      if (chunk) {
        output.push(chunk);
      } else {
        break;
      }
    }

    if (final && this.buffer.trim()) {
      output.push(this.buffer.trim());
      this.buffer = "";
    }

    return output;
  }
}

export class VoiceSessionCore {
  constructor({
    sessionId,
    systemPrompt = "",
    maxHistory = 24,
  } = {}) {
    if (typeof sessionId !== "string" || !sessionId.trim()) {
      throw new TypeError("A session ID is required.");
    }

    if (!Number.isInteger(maxHistory) || maxHistory < 1) {
      throw new TypeError("maxHistory must be positive.");
    }

    this.id = sessionId;
    this.systemPrompt = systemPrompt;
    this.maxHistory = maxHistory;

    this.state = STATES.IDLE;
    this.history = [];
    this.active = null;

    this.turnId = 0;
    this.responseCounter = 0;
    this.epoch = 0;
    this.sequence = 0;

    this.muted = false;
    this.closed = false;
    this.interruptionNote = null;

    this.seenSequences = new Set();
    this.seenOrder = [];
  }

  transition(next, reason = "") {
    if (!Object.hasOwn(TRANSITIONS, next)) {
      throw new TypeError("Unknown voice session state.");
    }

    if (next === this.state) return false;

    if (
      next !== STATES.RECOVERING &&
      next !== STATES.SESSION_ENDED &&
      !TRANSITIONS[this.state].includes(next)
    ) {
      return false;
    }

    const previous = this.state;
    this.state = next;

    return { previous, state: next, reason };
  }

  nextEvent(type, body = {}) {
    this.sequence += 1;

    return {
      type,
      session_id: this.id,
      seq: this.sequence,
      epoch: this.epoch,
      ...body,
    };
  }

  acceptClientSequence(sequence) {
    if (sequence === undefined || sequence === null) return true;

    if (!Number.isInteger(sequence) || sequence < 0) {
      return false;
    }

    if (this.seenSequences.has(sequence)) return false;

    this.seenSequences.add(sequence);
    this.seenOrder.push(sequence);

    if (this.seenOrder.length > 256) {
      const oldest = this.seenOrder.shift();
      this.seenSequences.delete(oldest);
    }

    return true;
  }

  start() {
    if (this.closed) throw new Error("Session is closed.");

    return this.transition(STATES.LISTENING, "session_ready");
  }

  beginUserTurn(text) {
    if (this.closed) throw new Error("Session is closed.");

    if (typeof text !== "string" || !text.trim()) {
      throw new TypeError("User transcript must not be empty.");
    }

    if (this.active) {
      this.cancelActive("new_user_turn");
    }

    const content = text.trim();

    this.turnId += 1;
    this.history.push({ role: "user", content });

    this.transition(STATES.THINKING, "user_input");

    const previous = this.history
      .slice(0, -1)
      .filter(message =>
        message.role === "user" || message.role === "assistant"
      )
      .slice(-this.maxHistory);

    const messages = [];

    if (this.systemPrompt) {
      messages.push({
        role: "system",
        content: this.systemPrompt,
      });
    }

    if (this.interruptionNote && previous.length) {
      messages.push({
        role: "system",
        content:
          `Your previous reply was interrupted after: ` +
          `"${this.interruptionNote}". Do not repeat it unless asked.`,
      });
    }

    this.interruptionNote = null;
    messages.push(...previous);
    messages.push({ role: "user", content });

    return {
      turnId: this.turnId,
      messages,
    };
  }

  startResponse() {
    if (this.closed) throw new Error("Session is closed.");
    if (this.active) throw new Error("A response is already active.");

    const response = {
      id: ++this.responseCounter,
      turnId: this.turnId,
      text: "",
      sentences: [],
      chunkSeq: 0,
      finishedSending: false,
      playbackFinished: false,
      played: null,
      cancelled: false,
    };

    this.active = response;

    this.history.push({
      role: "assistant",
      content: "",
    });

    response.historyEntry = this.history[this.history.length - 1];

    return response;
  }

  appendText(responseId, delta) {
    const response = this.#active(responseId);

    if (typeof delta !== "string") {
      throw new TypeError("Response delta must be text.");
    }

    response.text += delta;
    response.historyEntry.content = response.text;

    return response.text;
  }

  addSentence(responseId, text) {
    const response = this.#active(responseId);

    if (typeof text !== "string" || !text.trim()) {
      throw new TypeError("Sentence text must not be empty.");
    }

    const sentence = {
      text: text.trim(),
      words: [],
      audio: false,
    };

    response.sentences.push(sentence);

    return response.sentences.length - 1;
  }

  addWordMetadata(responseId, sentenceIndex, word) {
    const response = this.#active(responseId);
    const sentence = response.sentences[sentenceIndex];

    if (!sentence || !word || typeof word.text !== "string") {
      throw new TypeError("Invalid word metadata.");
    }

    const offset = Number(word.offset_ms);

    if (!Number.isFinite(offset) || offset < 0) {
      throw new TypeError("Invalid word playback offset.");
    }

    sentence.words.push({
      text: word.text,
      offset_ms: offset,
    });
  }

  markAudioSent(responseId, sentenceIndex) {
    const response = this.#active(responseId);
    const sentence = response.sentences[sentenceIndex];

    if (!sentence) throw new Error("Unknown sentence.");

    sentence.audio = true;

    if (this.state === STATES.THINKING) {
      this.transition(STATES.GENERATING_SPEECH, "first_sentence");
    }

    if (this.state === STATES.GENERATING_SPEECH) {
      this.transition(STATES.PAL_SPEAKING, "first_audio");
    }
  }

  markFinishedSending(responseId) {
    const response = this.#active(responseId);
    response.finishedSending = true;
  }

  markPlaybackFinished(responseId) {
    const response = this.#active(responseId);

    if (!response.finishedSending) {
      return false;
    }

    response.playbackFinished = true;
    return true;
  }

  updatePlayback(responseId, sentenceIndex, sentencePlayedMs) {
    const response = this.#active(responseId);

    if (
      !Number.isInteger(sentenceIndex) ||
      sentenceIndex < 0 ||
      sentenceIndex >= response.sentences.length ||
      !Number.isFinite(sentencePlayedMs) ||
      sentencePlayedMs < 0
    ) {
      return false;
    }

    response.played = {
      sentence_idx: sentenceIndex,
      sentence_played_ms: sentencePlayedMs,
    };

    return true;
  }

  spokenText(response = this.active) {
    if (!response?.played) return "";

    const { sentence_idx: index, sentence_played_ms: elapsed } =
      response.played;

    const completed = response.sentences
      .slice(0, index)
      .map(sentence => sentence.text);

    const current = response.sentences[index];

    if (current && elapsed > 0) {
      const words = current.words
        .filter(word => word.offset_ms <= elapsed)
        .map(word => word.text);

      if (words.length) {
        completed.push(words.join(" ") + "…");
      }
    }

    return completed.join(" ").trim();
  }

  cancelActive(reason = "cancelled", played = null) {
    const response = this.active;

    if (!response) return "";

    if (played) {
      this.updatePlayback(
        response.id,
        played.sentence_idx,
        played.sentence_played_ms,
      );
    }

    const spoken = this.spokenText(response);

    response.cancelled = true;

    if (spoken) {
      response.historyEntry.content = spoken;
    } else {
      const index = this.history.indexOf(response.historyEntry);
      if (index >= 0) this.history.splice(index, 1);
    }

    this.interruptionNote = response.sentences.length ? spoken : null;

    this.active = null;
    this.epoch += 1;

    return {
      responseId: response.id,
      reason,
      spokenText: spoken,
    };
  }

  complete(responseId) {
    const response = this.#active(responseId);

    if (!response.finishedSending || !response.playbackFinished) {
      return false;
    }

    this.active = null;

    if (
      this.state === STATES.PAL_SPEAKING ||
      this.state === STATES.GENERATING_SPEECH
    ) {
      this.transition(STATES.LISTENING, "response_complete");
    }

    return true;
  }

  setMuted(value) {
    this.muted = Boolean(value);
    return this.muted;
  }

  close() {
    if (this.closed) return null;

    const cancelled = this.active
      ? this.cancelActive("session_closed")
      : null;

    this.closed = true;
    this.transition(STATES.SESSION_ENDED, "session_closed");

    return cancelled;
  }

  #active(responseId) {
    if (
      !this.active ||
      this.active.id !== responseId ||
      this.active.cancelled
    ) {
      throw new Error("Response is no longer active.");
    }

    return this.active;
  }
}

export { STATES as VOICE_STATES };
