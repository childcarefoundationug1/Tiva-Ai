"""Streaming chat-completions client using the widely used OpenAI-compatible request shape
(POST {base}/chat/completions, stream=true, SSE `data:` lines). Base URL, key and model come
from the environment so keys stay on the server. UNVERIFIED against your chosen provider."""
import json, os
class OpenAICompatLlm:
    def __init__(self, base_url=None, api_key=None, model=None):
        self.base = (base_url or os.environ["PAL_LLM_BASE_URL"]).rstrip("/")
        self.key = api_key or os.environ["PAL_LLM_API_KEY"]
        self.model = model or os.environ["PAL_LLM_MODEL"]
    async def stream(self, messages):
        import aiohttp
        body = {"model": self.model, "messages": messages, "stream": True}
        hdr = {"Authorization": "Bearer " + self.key, "Content-Type": "application/json"}
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=120)) as s:
            async with s.post(self.base + "/chat/completions", json=body, headers=hdr) as r:
                if r.status != 200: raise RuntimeError("llm http %s" % r.status)
                async for raw in r.content:
                    line = raw.decode("utf-8", "ignore").strip()
                    if not line.startswith("data:"): continue
                    data = line[5:].strip()
                    if data == "[DONE]": return
                    try: delta = json.loads(data)["choices"][0]["delta"].get("content")
                    except Exception: continue
                    if delta: yield delta
