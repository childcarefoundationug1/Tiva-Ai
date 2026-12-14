export const VOICE_SAMPLE_RATE = 16000;
export const VOICE_CHANNELS = 1;
export const VOICE_BITS_PER_SAMPLE = 16;

export const VAD_CONFIG = Object.freeze({
  frameMs: 20,
  prerollMs: 300,
  minimumRms: 300,
  noiseFloor: 150,
  speechRatio: 3,
  speechStartMs: 120,
  silenceEndMs: 300,
  maximumUtteranceMs: 15000,
});

function asPcmBytes(value) {
  if (value instanceof Uint8Array) return value;

  if (value instanceof ArrayBuffer) {
    return new Uint8Array(value);
  }

  if (ArrayBuffer.isView(value)) {
    return new Uint8Array(
      value.buffer,
      value.byteOffset,
      value.byteLength,
    );
  }

  throw new TypeError("PCM audio must be binary.");
}

export function calculateRms(value) {
  const bytes = asPcmBytes(value);

  if (bytes.byteLength < 2 || bytes.byteLength % 2 !== 0) {
    throw new TypeError("Invalid PCM16 audio.");
  }

  const view = new DataView(
    bytes.buffer,
    bytes.byteOffset,
    bytes.byteLength,
  );

  const samples = bytes.byteLength / 2;
  let energy = 0;

  for (let index = 0; index < samples; index++) {
    const sample = view.getInt16(index * 2, true);
    energy += sample * sample;
  }

  return Math.sqrt(energy / samples);
}

export function pcm16ToWav(value) {
  const pcm = asPcmBytes(value);

  if (pcm.byteLength === 0 || pcm.byteLength % 2 !== 0) {
    throw new TypeError("Invalid PCM16 audio payload.");
  }

  const output = new Uint8Array(44 + pcm.byteLength);
  const view = new DataView(output.buffer);

  function writeText(offset, text) {
    for (let index = 0; index < text.length; index++) {
      output[offset + index] = text.charCodeAt(index);
    }
  }

  writeText(0, "RIFF");
  view.setUint32(4, 36 + pcm.byteLength, true);
  writeText(8, "WAVE");
  writeText(12, "fmt ");
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true);
  view.setUint16(22, VOICE_CHANNELS, true);
  view.setUint32(24, VOICE_SAMPLE_RATE, true);
  view.setUint32(
    28,
    VOICE_SAMPLE_RATE * VOICE_CHANNELS * 2,
    true,
  );
  view.setUint16(32, VOICE_CHANNELS * 2, true);
  view.setUint16(34, VOICE_BITS_PER_SAMPLE, true);
  writeText(36, "data");
  view.setUint32(40, pcm.byteLength, true);

  output.set(pcm, 44);

  return output;
}

export function bytesToBase64(value) {
  const bytes = asPcmBytes(value);
  const chunkSize = 0x8000;
  let binary = "";

  for (let offset = 0; offset < bytes.length; offset += chunkSize) {
    const chunk = bytes.subarray(
      offset,
      Math.min(offset + chunkSize, bytes.length),
    );

    binary += String.fromCharCode(...chunk);
  }

  return btoa(binary);
}

export class VoiceActivityDetector {
  constructor(config = {}) {
    this.config = Object.freeze({
      ...VAD_CONFIG,
      ...config,
    });

    this.reset();
  }

  reset() {
    this.preroll = [];
    this.frames = [];
    this.speechMs = 0;
    this.silenceMs = 0;
    this.utteranceMs = 0;
    this.noiseRms = this.config.noiseFloor;
    this.speaking = false;
    this.pendingSpeech = [];
  }

  process(value, durationMs = this.config.frameMs) {
    const pcm = asPcmBytes(value);

    if (
      !Number.isFinite(durationMs) ||
      durationMs <= 0 ||
      durationMs > 100
    ) {
      throw new TypeError("Invalid audio frame duration.");
    }

    const rms = calculateRms(pcm);
    const threshold = Math.max(
      this.config.minimumRms,
      this.noiseRms * this.config.speechRatio,
    );

    const isSpeech = rms >= threshold;

    if (!this.speaking) {
      if (!isSpeech) {
        this.noiseRms =
          this.noiseRms * 0.95 + rms * 0.05;

        // Sub-threshold fragments must not accumulate across separate
        // pauses; otherwise unrelated noise can eventually trigger speech.
        this.pendingSpeech = [];
        this.speechMs = 0;

        this.preroll.push(pcm.slice());

        const maximumFrames = Math.ceil(
          this.config.prerollMs / durationMs,
        );

        while (this.preroll.length > maximumFrames) {
          this.preroll.shift();
        }

        return {
          type: "silence",
          rms,
        };
      }

      this.pendingSpeech.push(pcm.slice());
      this.speechMs += durationMs;

      if (this.speechMs < this.config.speechStartMs) {
        return {
          type: "speech_pending",
          rms,
        };
      }

      this.speaking = true;
      this.frames = [
        ...this.preroll,
        ...this.pendingSpeech,
      ];

      this.utteranceMs =
        (this.frames.length * durationMs);

      this.preroll = [];
      this.pendingSpeech = [];
      this.silenceMs = 0;

      return {
        type: "speech_start",
        rms,
        audio: this.frames.map(frame => frame.slice()),
      };
    }

    this.frames.push(pcm.slice());
    this.utteranceMs += durationMs;

    if (isSpeech) {
      this.silenceMs = 0;
    } else {
      this.silenceMs += durationMs;
    }

    if (
      this.utteranceMs >= this.config.maximumUtteranceMs
    ) {
      return this.finish("maximum_duration", rms);
    }

    if (this.silenceMs >= this.config.silenceEndMs) {
      return this.finish("silence", rms);
    }

    return {
      type: "speech",
      rms,
    };
  }

  finish(reason = "manual", rms = 0) {
    if (!this.speaking || this.frames.length === 0) {
      return {
        type: "silence",
        rms,
      };
    }

    const audio = this.frames;
    const durationMs = this.utteranceMs;

    this.reset();

    return {
      type: "speech_end",
      reason,
      durationMs,
      rms,
      audio,
    };
  }
}
