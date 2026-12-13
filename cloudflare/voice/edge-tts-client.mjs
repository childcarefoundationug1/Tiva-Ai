import {
  generateSecMsGec,
  createConnectionId,
  buildSsml,
  buildSpeechConfig,
  buildProtocolMessage,
  parseProtocolText,
  extractAudioFrame,
} from "./edge-tts-protocol.mjs";

const TRUSTED_CLIENT_TOKEN = "6A5AA1D4EAFF4E9FB37E23D68491D6F4";
const CHROMIUM_VERSION = "155.0.4283.45";
const SEC_MS_GEC_VERSION = `2-${CHROMIUM_VERSION}`;

const ENDPOINT =
  "wss://api.msedgeservices.com/tts/cognitiveservices/websocket/v1";

const ORIGIN =
  "chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold";

function randomMuid() {
  return Array.from(
    crypto.getRandomValues(new Uint8Array(16)),
    byte => byte.toString(16).padStart(2, "0"),
  ).join("").toUpperCase();
}

function formatTimestamp(date = new Date()) {
  const weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
  const months = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun",
    "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
  ];

  const pad = value => String(value).padStart(2, "0");

  return (
    `${weekdays[date.getUTCDay()]} ` +
    `${months[date.getUTCMonth()]} ` +
    `${pad(date.getUTCDate())} ` +
    `${date.getUTCFullYear()} ` +
    `${pad(date.getUTCHours())}:` +
    `${pad(date.getUTCMinutes())}:` +
    `${pad(date.getUTCSeconds())} ` +
    "GMT+0000 (Coordinated Universal Time)"
  );
}

export function buildEdgeTtsUrl(now = Date.now()) {
  const url = new URL(ENDPOINT);

  url.searchParams.set("Ocp-Apim-Subscription-Key", TRUSTED_CLIENT_TOKEN);
  url.searchParams.set("ConnectionId", createConnectionId());

  return generateSecMsGec(now).then(token => {
    url.searchParams.set("Sec-MS-GEC", token);
    url.searchParams.set("Sec-MS-GEC-Version", SEC_MS_GEC_VERSION);
    return url.toString();
  });
}

export function buildEdgeTtsHeaders() {
  return {
    "Upgrade": "websocket",
    "Pragma": "no-cache",
    "Cache-Control": "no-cache",
    "Origin": ORIGIN,
    "User-Agent":
      `Mozilla/5.0 (Windows NT 10.0; Win64; x64) ` +
      `AppleWebKit/537.36 (KHTML, like Gecko) ` +
      `Chrome/155.0.0.0 Safari/537.36 Edg/155.0.0.0`,
    "Accept-Language": "en-US,en;q=0.9",
    "Cookie": `muid=${randomMuid()};`,
  };
}

export function buildSpeechConfigMessage(date = new Date()) {
  const timestamp = formatTimestamp(date);

  const config = JSON.parse(buildSpeechConfig());

  config.context.synthesis.audio.metadataoptions = {
    sentenceBoundaryEnabled: "false",
    wordBoundaryEnabled: "true",
  };

  return (
    `X-Timestamp:${timestamp}\r\n` +
    "Content-Type:application/json; charset=utf-8\r\n" +
    "Path:speech.config\r\n\r\n" +
    JSON.stringify(config) +
    "\r\n"
  );
}

export function buildSsmlMessage(
  text,
  requestId,
  date = new Date(),
) {
  const timestamp = formatTimestamp(date);
  const ssml = buildSsml(text);

  return buildProtocolMessage(
    {
      "X-RequestId": requestId,
      "Content-Type": "application/ssml+xml",
      "X-Timestamp": `${timestamp}Z`,
      "Path": "ssml",
    },
    ssml,
  );
}

function parseJsonBody(body, path) {
  try {
    return JSON.parse(body);
  } catch {
    throw new Error(`Invalid Edge TTS ${path} response.`);
  }
}


export async function synthesizeEdgeTts(
  text,
  {
    signal,
    onAudio,
    onMetadata,
    fetchImpl = fetch,
    timeoutMs = 30000,
  } = {},
) {
  if (typeof text !== "string" || !text.trim()) {
    throw new TypeError("Speech text must not be empty.");
  }

  if (signal?.aborted) {
    throw new DOMException("Speech cancelled.", "AbortError");
  }

  if (typeof onAudio !== "function") {
    throw new TypeError("onAudio callback is required.");
  }

  const url = await buildEdgeTtsUrl();

  const controller = new AbortController();
  const abort = () => controller.abort();

  signal?.addEventListener("abort", abort, { once: true });

  const timer = setTimeout(
    () => controller.abort(),
    timeoutMs,
  );

  let socket;
  let audioBytes = 0;
  let audioFrames = 0;
  let turnEnded = false;
  let callbackChain = Promise.resolve();

  try {
    const handshakeUrl = new URL(url);

    if (handshakeUrl.protocol !== "wss:") {
      throw new Error("Edge TTS WebSocket URL must use wss.");
    }

    // Cloudflare fetch() WebSocket upgrades require HTTPS, not WSS.
    handshakeUrl.protocol = "https:";

    const response = await fetchImpl(handshakeUrl.toString(), {
      method: "GET",
      headers: buildEdgeTtsHeaders(),
      signal: controller.signal,
    });

    socket = response?.webSocket;

    if (!socket) {
      const status = response?.status ?? "unknown";
      const diagnostics = {
        status,
        statusText: response?.statusText || "",
        retryAfter: response?.headers?.get("retry-after") || null,
        cdnTraceId: response?.headers?.get("x-cdn-traceid") || null,
        contentType: response?.headers?.get("content-type") || null,
        server: response?.headers?.get("server") || null,
      };


      throw new Error(
        `Edge TTS WebSocket handshake failed: ${
          JSON.stringify(diagnostics)
        }`,
      );
    }

    socket.accept();
    socket.binaryType = "arraybuffer";

    const requestId = createConnectionId();
    const started = new Promise((resolve, reject) => {
      let settled = false;

      const finish = (error, result) => {
        if (settled) return;
        settled = true;
        error ? reject(error) : resolve(result);
      };

      const cleanup = () => {
        socket.removeEventListener("message", handleMessage);
        socket.removeEventListener("error", handleError);
        socket.removeEventListener("close", handleClose);
        controller.signal.removeEventListener("abort", handleAbort);
      };

      const succeed = result => {
        cleanup();
        finish(null, result);
      };

      const fail = error => {
        cleanup();
        finish(error instanceof Error ? error : new Error(String(error)));
      };

      const handleAbort = () => {
        fail(new DOMException("Speech cancelled or timed out.", "AbortError"));
      };

      const handleError = () => {
        fail(new Error("Edge TTS WebSocket connection error."));
      };

      const handleClose = event => {
        if (!turnEnded) {
          fail(
            new Error(
              `Edge TTS connection closed before turn.end (${event.code}).`,
            ),
          );
        }
      };

      const handleMessage = event => {
        try {
          if (typeof event.data === "string") {
            const parsed = parseProtocolText(event.data);
            const path = parsed.headers.path;

            if (path === "turn.start") {
              return;
            }

            if (path === "audio.metadata") {
              const metadata = parseJsonBody(
                parsed.body,
                "audio metadata",
              );

              callbackChain = callbackChain
                .then(() => onMetadata?.(metadata))
                .catch(fail);

              return;
            }

            if (path === "turn.end") {
              turnEnded = true;

              callbackChain.then(() => {
                if (audioFrames === 0) {
                  fail(new Error("Edge TTS returned no audio."));
                  return;
                }

                succeed({
                  audioBytes,
                  audioFrames,
                  requestId,
                  voice: "en-US-AriaNeural",
                });
              }).catch(fail);

              return;
            }

            if (path === "response") {
              return;
            }

            throw new Error(
              `Unexpected Edge TTS response path: ${path || "missing"}`,
            );
          }

          const frame = extractAudioFrame(
            event.data instanceof ArrayBuffer
              ? new Uint8Array(event.data)
              : new Uint8Array(event.data.buffer),
          );

          if (!/Path:audio(?:\r?\n|$)/i.test(frame.header)) {
            return;
          }

          if (frame.audio.byteLength === 0) return;

          audioFrames += 1;
          audioBytes += frame.audio.byteLength;

          callbackChain = callbackChain
            .then(() => onAudio(frame.audio))
            .catch(fail);
        } catch (error) {
          fail(error);
        }
      };

      socket.addEventListener("message", handleMessage);
      socket.addEventListener("error", handleError);
      socket.addEventListener("close", handleClose);
      controller.signal.addEventListener("abort", handleAbort, {
        once: true,
      });

      try {
        socket.send(buildSpeechConfigMessage());
        socket.send(
          buildSsmlMessage(text, requestId),
        );
      } catch (error) {
        fail(error);
      }
    });

    return await started;
  } finally {
    clearTimeout(timer);
    signal?.removeEventListener("abort", abort);

    if (socket && socket.readyState < 2) {
      try {
        socket.close(1000, "Speech complete");
      } catch {
        // The connection may already have closed.
      }
    }
  }
}
