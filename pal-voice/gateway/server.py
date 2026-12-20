"""aiohttp server: control plane (session + ticket) and WSS data plane in one small async service.
Run:  python -m gateway.server      (needs: pip install aiohttp edge-tts)"""
import asyncio, base64, hashlib, hmac, json, logging, os, secrets, time
from pathlib import Path
from aiohttp import web, WSMsgType
from .adapters.base import NoStt
from .adapters.tts_edge import EdgeTts
from .config import Config
from .protocol import unpack_up
from .session import VoiceSession

log = logging.getLogger("pal.server")

class Tickets:
    """Single-use, short-lived tickets bound to a session and Firebase UID."""
    def __init__(self, secret):
        if not secret or len(secret) < 32:
            raise ValueError("PAL_SECRET must contain at least 32 characters")
        self.secret = secret
        self.used = {}

    def _sig(self, body):
        return base64.urlsafe_b64encode(
            hmac.new(self.secret, body.encode(), hashlib.sha256).digest()[:18]
        ).decode()

    def issue(self, sid, uid, ttl=60):
        body = "%s.%s.%d" % (sid, uid, int(time.time()) + ttl)
        return body + "." + self._sig(body)

    def consume(self, ticket):
        try:
            sid, uid, exp, sig = ticket.rsplit(".", 3)
            body = "%s.%s.%s" % (sid, uid, exp)
            expiry = int(exp)
        except Exception:
            return None

        now = int(time.time())
        if (expiry < now or expiry > now + 60
                or ticket in self.used
                or not hmac.compare_digest(sig, self._sig(body))):
            return None

        self.used = {t: e for t, e in self.used.items() if e >= now}
        self.used[ticket] = expiry
        return sid, uid

def build_providers():
    stt = NoStt()
    if os.environ.get("PAL_STT_BASE_URL"):
        from .adapters.stt_http import HttpStt
        stt = HttpStt()
    return stt


def authorised(request):
    expected = os.environ.get("PAL_API_TOKEN", "")
    supplied = request.headers.get("Authorization", "")
    return bool(expected) and hmac.compare_digest(
        supplied, "Bearer " + expected
    )


async def create_session(request):
    if not authorised(request):
        return web.json_response({"code": "unauthorized"}, status=401)

    uid = request.headers.get("X-Tiva-Firebase-Uid", "")
    firebase_token = request.headers.get("X-Tiva-Firebase-Token", "")

    if not uid or len(uid) > 128 or not firebase_token or len(firebase_token) > 16384:
        return web.json_response({"code": "invalid_identity"}, status=400)

    app = request.app
    now = time.time()

    # Remove expired, unclaimed session credentials.
    expired = [
        sid for sid, auth in app["session_auth"].items()
        if auth["expires_at"] <= now
    ]
    for expired_sid in expired:
        app["session_auth"].pop(expired_sid, None)

    # Bound memory and pending Firebase-token retention.
    if len(app["session_auth"]) >= 256:
        return web.json_response(
            {"code": "too_many_pending_sessions"}, status=503
        )

    sid = "s_" + secrets.token_urlsafe(18)
    app["session_auth"][sid] = {
        "uid": uid,
        "firebase_token": firebase_token,
        "expires_at": now + 60,
    }

    ticket = app["tickets"].issue(sid, uid)
    return web.json_response({
        "session_id": sid,
        "ws_url": "/v1/voice/stream",
        "ws_ticket": ticket,
        "formats": {
            "uplink": "pcm_s16le_16000_mono_20ms",
            "downlink": "mp3_per_sentence"
        },
        "limits": {"idle_s": 600}
    })

async def healthz(request): return web.json_response({"ok": True, "sessions": len(request.app["sessions"])})
async def index(request): return web.FileResponse(Path(__file__).resolve().parent.parent / "client" / "index.html")

async def ws_handler(request):
    app = request.app; ws = web.WebSocketResponse(heartbeat=15, max_msg_size=1 << 20); await ws.prepare(request)
    try: hello = await asyncio.wait_for(ws.receive_json(), 10)
    except Exception: await ws.close(code=4001); return ws
    identity = (
        app["tickets"].consume(hello.get("ticket", ""))
        if hello.get("type") == "session.hello"
        else None
    )
    sid, uid = identity if identity else (None, None)
    auth = app["session_auth"].pop(sid, None) if sid else None

    if (
        not sid
        or not auth
        or auth["uid"] != uid
        or auth.get("expires_at", 0) <= time.time()
    ):
        await ws.send_json({
            "type": "error",
            "code": "bad_ticket",
            "retryable": False
        })
        await ws.close(code=4002)
        return ws

    lock = asyncio.Lock()
    async def sj(d):
        async with lock:
            if not ws.closed: await ws.send_str(json.dumps(d))
    async def sb(b):
        async with lock:
            if not ws.closed: await ws.send_bytes(b)
    cfg = app["cfg"]
    stt = app["providers"]
    from .adapters.llm_tiva import TivaLlm
    llm = TivaLlm(auth["firebase_token"])
    s = VoiceSession(sid, sj, sb, stt, llm, EdgeTts(cfg.voice), cfg)
    app["sessions"][sid] = s
    await sj({"type": "session.ready", "session_id": sid, "formats": {"uplink": "pcm_s16le_16000_mono", "downlink": "mp3"},
              "stt": not isinstance(stt, NoStt), "llm": True})
    await s.start()
    try:
        async for msg in ws:
            if msg.type == WSMsgType.BINARY:
                try: seq, cap, pcm = unpack_up(msg.data)
                except ValueError: continue
                await s.on_audio(seq, cap, pcm)
            elif msg.type == WSMsgType.TEXT:
                try: d = json.loads(msg.data)
                except ValueError: continue
                await s.handle_control(d)
    finally:
        await s.close("socket_closed"); app["sessions"].pop(sid, None)
    return ws

def make_app():
    app = web.Application()
    app["cfg"] = Config(); app["providers"] = build_providers(); app["sessions"] = {}
    app["tickets"] = Tickets(os.environ.get("PAL_SECRET", "").encode())
    app["session_auth"] = {}
    app.add_routes([web.get("/healthz", healthz),
                    web.post("/v1/voice/sessions", create_session), web.get("/v1/voice/stream", ws_handler)])
    return app

if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO)
    web.run_app(make_app(), host=os.environ.get("PAL_HOST", "127.0.0.1"), port=int(os.environ.get("PAL_PORT", "8080")))
