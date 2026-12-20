"""Edge TTS (pip package `edge-tts`). Unofficial wrapper around Microsoft's online read-aloud
service: no API key, but also no SLA and it can change or break. Output is MP3 (24 kHz mono in
current versions). Word timing availability depends on the installed version: UNVERIFIED here."""
class EdgeTts:
    def __init__(self, voice="en-US-AriaNeural"): self.voice = voice
    async def synthesize(self, text, rate="+0%", pitch="+0Hz", token=None):
        import edge_tts
        try:
            comm = edge_tts.Communicate(text, self.voice, rate=rate, pitch=pitch, boundary="WordBoundary")
        except TypeError:
            comm = edge_tts.Communicate(text, self.voice, rate=rate, pitch=pitch)
        agen = comm.stream()
        try:
            async for ch in agen:
                if token is not None and token.cancelled: break
                t = ch.get("type")
                if t == "audio": yield {"kind": "audio", "data": ch["data"]}
                elif t == "WordBoundary":
                    yield {"kind": "word", "offset_ms": ch["offset"] / 10000.0, "text": ch.get("text", "")}
        finally:
            await agen.aclose()       # closes the upstream connection: no background generation
