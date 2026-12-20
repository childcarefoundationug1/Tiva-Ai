"""Utterance-level STT over an OpenAI-compatible /audio/transcriptions endpoint (multipart WAV).
This is NOT streaming recognition: one request per finished utterance, no partials.
Edge TTS has no speech recognition, so some STT provider is required for voice input."""
import io, os, wave
class HttpStt:
    def __init__(self, base_url=None, api_key=None, model=None):
        self.base = (base_url or os.environ["PAL_STT_BASE_URL"]).rstrip("/")
        self.key = api_key or os.environ["PAL_STT_API_KEY"]
        self.model = model or os.environ.get("PAL_STT_MODEL", "")
    async def transcribe(self, pcm, sample_rate=16000):
        import aiohttp
        buf = io.BytesIO()
        with wave.open(buf, "wb") as w: w.setnchannels(1); w.setsampwidth(2); w.setframerate(sample_rate); w.writeframes(pcm)
        form = aiohttp.FormData(); form.add_field("file", buf.getvalue(), filename="u.wav", content_type="audio/wav")
        if self.model: form.add_field("model", self.model)
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=60)) as s:
            async with s.post(self.base + "/audio/transcriptions", data=form,
                              headers={"Authorization": "Bearer " + self.key}) as r:
                if r.status != 200: raise RuntimeError("stt http %s" % r.status)
                return (await r.json()).get("text", "")
