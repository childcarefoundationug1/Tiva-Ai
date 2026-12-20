"""Provider interfaces. Cancellation = cancel the asyncio task / close the async generator."""
class SttAdapter:
    async def transcribe(self, pcm16_16k: bytes, sample_rate: int = 16000) -> str: raise NotImplementedError
class LlmAdapter:
    def stream(self, messages): raise NotImplementedError          # async generator of text deltas
class TtsAdapter:
    def synthesize(self, text, rate, pitch, token): raise NotImplementedError
    # async generator of {"kind":"audio","data":bytes} | {"kind":"word","offset_ms":float,"text":str}

class ProviderNotConfigured(Exception): pass
class NoStt(SttAdapter):
    async def transcribe(self, pcm, sample_rate=16000): raise ProviderNotConfigured("stt_not_configured")
class NoLlm(LlmAdapter):
    async def stream(self, messages):
        raise ProviderNotConfigured("llm_not_configured")
        yield ""
