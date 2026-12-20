# PAL Voice Gateway (V1)

Independent async backend for live voice: real mic audio in, streaming LLM, Edge TTS out,
with barge-in that destroys the interrupted response. No UI code, nothing from the PAL app is touched.

## Run (Termux or any machine with Python 3.10+)
    pip install -r requirements.txt
    ./run.sh                       # then open http://127.0.0.1:8080 in the phone browser
    python -m unittest tests.test_core -v

`127.0.0.1` counts as a secure context, so the browser allows the microphone there.

## What is implemented and tested (stdlib only, 12 tests pass)
- Binary framing, state machine, adaptive-floor VAD, contextual endpointing (+ hold-and-merge for unfinished sentences).
- Response pipeline: LLM stream -> sentence segmenter -> TTS per sentence -> frames tagged `response_id`/`sentence_idx`/`chunk_seq`.
- Barge-in: client gate + server cancel tokens; late frames dropped; history truncated to what was actually spoken;
  new turn gets the interruption note. Tests prove zero audio after `response.cancelled`, idempotent duplicates,
  never two active responses, speaking-while-generating, and clean close during playback.
- One-time signed WebSocket tickets; provider keys only from server environment.

## Written but NOT run here (no network or browser in the build sandbox)
- `server.py` (aiohttp), `tts_edge.py` (edge-tts), `llm_openai.py`, `stt_http.py`, `client/index.html`.
  First run is the real test. Expect small fixes.

## Honest limits
- **Edge TTS has no speech recognition.** Voice input needs an STT provider (`PAL_STT_*`, OpenAI-compatible
  transcription request shape, utterance-level, no partials). Without it, use the text box to test the rest.
- Edge TTS is an unofficial wrapper of a Microsoft online service: no key, no SLA, may change. Output is MP3, so the
  browser client decodes one sentence at a time. Word timings depend on the edge-tts version (unverified);
  without them, interrupted-reply truncation is sentence-level.
- No LLM is bundled. `PAL_DEV_STUB=1` is an echo stub for UI tests only, not a conversational engine.
- Not built yet: the native Android module (AudioRecord + AEC, AudioTrack, foreground service, Bluetooth), reconnect/resume,
  WebRTC. The browser client is a test harness for the real protocol, not the production audio path.
- Browser AEC quality varies; if PAL interrupts itself, use headphones.
