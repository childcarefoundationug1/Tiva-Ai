"""Test doubles. Used by tests; PAL_DEV_STUB=1 enables the echo LLM for offline UI testing only."""
import asyncio
class FakeStt:
    def __init__(self, text="hello there"): self.text = text; self.calls = 0
    async def transcribe(self, pcm, sample_rate=16000): self.calls += 1; await asyncio.sleep(0.01); return self.text
class FakeLlm:
    def __init__(self, deltas=None, delay=0.01):
        self.deltas = deltas or ["Hello", " there. ", "How are you? ", "Fine."]; self.delay = delay; self.cancelled = False
    async def stream(self, messages):
        self.last_messages = messages
        try:
            for d in self.deltas: await asyncio.sleep(self.delay); yield d
        except (asyncio.CancelledError, GeneratorExit): self.cancelled = True; raise
class EchoLlm(FakeLlm):
    async def stream(self, messages):
        t = [m for m in messages if m["role"] == "user"][-1]["content"]
        for d in ("You said: ", t, ". This is the dev stub, not a real model."): await asyncio.sleep(0.02); yield d
class FakeTts:
    def __init__(self, chunks=5, delay=0.01): self.chunks = chunks; self.delay = delay; self.closed = 0; self.started = 0
    async def synthesize(self, text, rate="+0%", pitch="+0Hz", token=None):
        self.started += 1
        try:
            for i, w in enumerate(text.split()): yield {"kind": "word", "offset_ms": i * 300.0, "text": w}
            for i in range(self.chunks): await asyncio.sleep(self.delay); yield {"kind": "audio", "data": b"AB%02d" % i}
        finally: self.closed += 1
