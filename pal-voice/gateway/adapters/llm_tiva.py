"""Authenticated streaming adapter for the existing TIVA Cloud API."""

import json
import os


class TivaLlm:
    def __init__(self, firebase_token):
        self.token = firebase_token
        self.base = os.environ.get(
            "TIVA_API_BASE_URL",
            "https://tiva-cloud-api.aevyron-dev.workers.dev",
        ).rstrip("/")

    async def stream(self, messages):
        import aiohttp

        # TIVA accepts user and assistant messages, not PAL system prompts.
        clean = [
            {"role": m["role"], "content": m["content"]}
            for m in messages
            if m.get("role") in ("user", "assistant")
            and isinstance(m.get("content"), str)
            and m["content"].strip()
        ][-24:]

        if not clean or clean[-1]["role"] != "user":
            raise RuntimeError("invalid_voice_messages")

        headers = {
            "Authorization": "Bearer " + self.token,
            "Content-Type": "application/json",
            "Accept": "text/event-stream",
        }
        body = {
            "messages": clean,
            "mode": "chat",
            "memories": [],
        }

        timeout = aiohttp.ClientTimeout(total=120)
        async with aiohttp.ClientSession(timeout=timeout) as session:
            async with session.post(
                self.base + "/v1/chat/stream",
                json=body,
                headers=headers,
            ) as response:
                if response.status != 200:
                    raise RuntimeError("tiva_http_%s" % response.status)

                async for raw in response.content:
                    line = raw.decode("utf-8", "ignore").strip()
                    if not line.startswith("data:"):
                        continue

                    data = line[5:].strip()
                    if not data:
                        continue

                    try:
                        event = json.loads(data)
                    except json.JSONDecodeError:
                        continue

                    if event.get("error"):
                        raise RuntimeError("tiva_stream_failed")

                    if event.get("done"):
                        return

                    delta = event.get("text")
                    if isinstance(delta, str) and delta:
                        yield delta
