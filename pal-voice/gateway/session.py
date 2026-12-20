"""VoiceSession: turn manager + response pipeline + barge-in. Transport-agnostic (send callbacks)."""
import asyncio, collections, logging, statistics
from .cancel import CancelToken
from .config import Config
from .delivery import DeliveryController, SentenceSegmenter
from .endpointing import endpoint_wait_ms, looks_incomplete
from .protocol import F_RESP_FINAL, F_SENT_FINAL, pack_down
from .states import State as S, can_transition
from .vad import EnergyVad

log = logging.getLogger("pal.session")
COLLECTING = (S.USER_SPEAKING, S.USER_PAUSED)

class ResponseTask:
    def __init__(self, rid, turn_id):
        self.id = rid; self.turn_id = turn_id; self.token = CancelToken()
        self.sentences = []; self.tasks = []; self.chunk_seq = 0; self.finished_sending = False
        self.played = None; self.entry = None; self.finish_timer = None

    def spoken_text(self):
        p = self.played
        if not p: return ""
        idx, ms = p.get("sentence_idx", 0), p.get("sentence_played_ms", 0)
        done = [s["text"] for s in self.sentences[:idx]]
        if idx < len(self.sentences):
            cur = self.sentences[idx]; words = [w for w in cur["words"] if w["offset_ms"] <= ms]
            if words and ms > 0: done.append(" ".join(w["text"] for w in words) + "\u2026")
        return " ".join(done).strip()

class VoiceSession:
    def __init__(self, session_id, send_json, send_bytes, stt, llm, tts, cfg=None):
        self.id = session_id; self._sj = send_json; self._sb = send_bytes
        self.stt, self.llm, self.tts = stt, llm, tts; self.cfg = cfg or Config()
        self.delivery = DeliveryController()
        self.state = S.IDLE; self.epoch = 0; self._cseq = 0; self.turn_id = 0; self._rc = 0
        self.active = None; self.history = []; self._note = None; self.muted = False; self.closed = False
        self.vad = EnergyVad(start_ms=self.cfg.vad_start_ms, end_ms=self.cfg.vad_end_ms)
        self._utt = bytearray(); self._last_pcm = b""; self._prefix = ""; self._extended = False; self._holding = False
        self._endpoint = self._turn = self._hold = None
        self._pauses = collections.deque(maxlen=10); self._tomb = set()
        self._seen = collections.deque(maxlen=256); self._seen_set = set()
        self.stats = {"frames_in": 0, "audio_out": 0, "late_dropped": 0}

    # ---------- helpers ----------
    async def emit(self, type_, **body):
        self._cseq += 1
        try: await self._sj({"type": type_, "session_id": self.id, "seq": self._cseq, "epoch": self.epoch, **body})
        except Exception as e: log.debug("send failed: %s", e)

    async def _to(self, new, reason=""):
        old = self.state
        if new == old: return True
        if not can_transition(old, new):
            log.warning("rejected transition %s -> %s", old.value, new.value); return False
        self.state = new
        await self.emit("state", state=new.value, prev=old.value, reason=reason); return True

    def _live(self, resp): return self.active is resp and not resp.token.cancelled and not self.closed
    def _cancel_task(self, t):
        if t and not t.done() and t is not asyncio.current_task(): t.cancel()

    async def start(self): await self._to(S.LISTENING, "session_ready")

    # ---------- uplink audio ----------
    async def on_audio(self, frame_seq, capture_ms, pcm):
        if self.closed or self.muted or self.state in (S.IDLE, S.SESSION_ENDED, S.RECOVERING): return
        for frame in self.vad.frames(pcm):
            self.stats["frames_in"] += 1
            ev = self.vad.push(frame)
            if ev == "speech_start": await self._on_speech_start(frame)
            elif self.state in COLLECTING and not self._holding: self._utt += frame
            if ev == "speech_end": await self._on_speech_end()

    async def _on_speech_start(self, frame):
        st = self.state; pre = self.vad.preroll_bytes()
        if st == S.LISTENING:
            self.turn_id += 1; self._prefix = ""; self._extended = False; self._holding = False
            self._utt = bytearray(pre); await self._to(S.USER_SPEAKING, "vad")
        elif st == S.USER_PAUSED:
            self._cancel_task(self._endpoint); self._cancel_task(self._hold)
            if self._pauses is not None and self.vad.pause_ms: self._pauses.append(self.vad.pause_ms)
            if self._holding: self._holding = False; self._utt = bytearray(pre)
            else: self._utt += frame
            await self._to(S.USER_SPEAKING, "speech_resumed")
        elif st == S.THINKING and self.active is None:           # STT in flight: user kept talking
            self._cancel_task(self._turn); self._utt = bytearray(self._last_pcm) + pre
            await self._to(S.USER_SPEAKING, "speech_resumed_during_stt")
        elif st in (S.THINKING, S.GENERATING_SPEECH, S.PAL_SPEAKING) and self.active:
            if st == S.PAL_SPEAKING and not self.cfg.server_bargein_speaking: return
            await self.barge_in(self.active.id, "server_vad")

    async def _on_speech_end(self):
        if self.state != S.USER_SPEAKING: return
        await self._to(S.USER_PAUSED, "silence")
        med = statistics.median(self._pauses) if self._pauses else 0
        wait = endpoint_wait_ms(self.cfg, len(self._utt) / 32.0, med)
        self._endpoint = asyncio.create_task(self._endpoint_timer(wait))

    async def _endpoint_timer(self, wait_ms):
        await asyncio.sleep(wait_ms / 1000.0)
        if self.state != S.USER_PAUSED or self._holding: return
        pcm = bytes(self._utt); self._last_pcm = pcm; self._utt = bytearray()
        await self._to(S.THINKING, "endpoint"); await self.emit("turn.endpoint", turn_id=self.turn_id, wait_ms=wait_ms)
        self._turn = asyncio.create_task(self._run_turn(pcm))

    async def _run_turn(self, pcm):
        try: text = (await self.stt.transcribe(pcm, 16000) or "").strip()
        except asyncio.CancelledError: raise
        except Exception as e:
            await self.emit("error", code=str(e) if "not_configured" in str(e) else "stt_failed", retryable=False)
            await self._to(S.LISTENING, "stt_error"); return
        if not text and not self._prefix:
            await self.emit("turn.discarded", turn_id=self.turn_id, reason="empty"); await self._to(S.LISTENING, "empty"); return
        full = (self._prefix + " " + text).strip()
        if looks_incomplete(full) and not self._extended:
            self._extended = True; self._prefix = full; self._holding = True
            await self._to(S.USER_PAUSED, "hold_for_continuation")
            self._hold = asyncio.create_task(self._hold_timer()); return
        self._prefix = ""; self._extended = False; self._holding = False
        await self._respond(full)

    async def _hold_timer(self):
        await asyncio.sleep(self.cfg.extend_ms / 1000.0)
        text, self._prefix, self._holding = self._prefix, "", False
        if await self._to(S.THINKING, "hold_expired"): await self._respond(text)

    # ---------- responses ----------
    async def _respond(self, text):
        if self.active: await self._cancel_active("superseded")      # never two responses
        self.history.append({"role": "user", "content": text})
        await self.emit("transcript.final", turn_id=self.turn_id, text=text)
        await self._start_response()

    def _messages(self):
        h = [dict(m) for m in self.history[:-1]][-self.cfg.max_history:]   # drop empty assistant entry
        if self._note is not None and h:
            h.insert(len(h) - 1, {"role": "system", "content":
                'Your previous reply was interrupted after: "%s". Do not repeat it unless asked.' % self._note})
        self._note = None
        return [{"role": "system", "content": self.cfg.system_prompt}] + h

    async def _start_response(self):
        self._rc += 1; resp = ResponseTask(self._rc, self.turn_id)
        resp.entry = {"role": "assistant", "content": ""}; self.history.append(resp.entry); self.active = resp
        msgs = self._messages(); q = asyncio.Queue()
        await self.emit("response.started", response_id=resp.id, turn_id=self.turn_id)
        resp.tasks = [asyncio.create_task(self._llm_worker(resp, msgs, q)),
                      asyncio.create_task(self._tts_worker(resp, q))]

    async def _llm_worker(self, resp, msgs, q):
        seg = SentenceSegmenter(self.cfg.max_words)
        try:
            async for d in self.llm.stream(msgs):
                if not self._live(resp): return
                resp.entry["content"] += d
                await self.emit("response.text_delta", response_id=resp.id, text=d)
                for s in seg.feed(d): await q.put(s)
            for s in seg.flush(): await q.put(s)
        except asyncio.CancelledError: raise
        except Exception as e:
            code = str(e) if "not_configured" in str(e) else "llm_failed"
            log.warning("llm error: %s", e); await self.emit("error", code=code, retryable=code == "llm_failed")
        await q.put(None)

    async def _tts_worker(self, resp, q):
        idx = 0
        try:
            while True:
                s = await q.get()
                if s is None: break
                if not self._live(resp): return
                plan = self.delivery.plan(s, idx); sent = {"text": s, "words": [], "audio": False}
                resp.sentences.append(sent)
                if self.state == S.THINKING: await self._to(S.GENERATING_SPEECH, "first_sentence")
                await self.emit("tts.sentence", response_id=resp.id, sentence_idx=idx, text=s, pause_after_ms=plan["pause_after_ms"])
                async for ev in self.tts.synthesize(s, plan["rate"], plan["pitch"], resp.token):
                    if not self._live(resp): return
                    if ev["kind"] == "word": sent["words"].append(ev)
                    elif ev["kind"] == "audio":
                        if not sent["audio"]:
                            sent["audio"] = True
                            if self.state == S.GENERATING_SPEECH: await self._to(S.PAL_SPEAKING, "first_audio")
                        await self._send_audio(resp, idx, 0, ev["data"])
                if not self._live(resp): return
                await self._send_audio(resp, idx, F_SENT_FINAL, b""); idx += 1
            if not self._live(resp): return
            resp.finished_sending = True
            if not resp.sentences:
                self.active = None; await self.emit("response.done", response_id=resp.id, text="", empty=True)
                await self._to(S.LISTENING, "empty_response"); return
            await self._send_audio(resp, idx - 1, F_RESP_FINAL, b"")
            await self.emit("response.done", response_id=resp.id, text=resp.entry["content"])
            resp.finish_timer = asyncio.create_task(self._finish_timeout(resp))
        except asyncio.CancelledError: raise
        except Exception as e:
            log.warning("tts error: %s", e)
            if self._live(resp):
                await self.emit("error", code="tts_failed", retryable=True); await self._cancel_active("tts_failed")
                await self._to(S.LISTENING, "tts_failed")

    async def _send_audio(self, resp, sidx, flags, payload):
        if not self._live(resp): return
        n = resp.chunk_seq; resp.chunk_seq += 1; self.stats["audio_out"] += 1
        try: await self._sb(pack_down(resp.id, sidx, n, flags, payload))
        except Exception as e: log.debug("send audio failed: %s", e)

    async def _finish_timeout(self, resp):
        await asyncio.sleep(self.cfg.playback_finish_timeout_s)
        if self.active is resp:
            await self._cancel_active("playback_timeout")
            if self.state in (S.PAL_SPEAKING, S.GENERATING_SPEECH):
                await self._to(S.LISTENING, "playback_timeout")

    async def _complete(self, resp):
        if self.active is not resp: return
        if resp.finish_timer and resp.finish_timer is not asyncio.current_task(): resp.finish_timer.cancel()
        self.active = None
        if self.state in (S.PAL_SPEAKING, S.GENERATING_SPEECH): await self._to(S.LISTENING, "response_complete")

    async def _cancel_active(self, reason):
        resp = self.active
        if resp is None: return
        resp.token.cancel(reason); self._tomb.add(resp.id)
        others = [t for t in resp.tasks + [resp.finish_timer] if t and t is not asyncio.current_task()]
        for t in others: t.cancel()
        await asyncio.gather(*others, return_exceptions=True)
        self.active = None; spoken = resp.spoken_text()
        if resp.entry in self.history:
            if spoken: resp.entry["content"] = spoken
            else: self.history.remove(resp.entry)
        self._note = spoken if resp.sentences else None
        self.epoch += 1
        await self.emit("response.cancelled", response_id=resp.id, reason=reason, spoken_text=spoken)

    async def barge_in(self, response_id, source, played=None):
        resp = self.active
        if resp is None or resp.id != response_id:        # stale or duplicate: idempotent
            self.stats["late_dropped"] += 1; return
        if played: resp.played = played
        await self._to(S.INTERRUPTED, source)
        await self._cancel_active("barge_in:" + source)
        self.turn_id += 1; self._prefix = ""; self._extended = False; self._holding = False
        self._utt = bytearray(self.vad.preroll_bytes()); self.vad.force_speaking()
        await self._to(S.USER_SPEAKING, "barge_in")

    # ---------- control events from the client ----------
    async def handle_control(self, msg):
        t = msg.get("type"); cs = msg.get("seq")
        if cs is not None:
            if cs in self._seen_set: return                         # duplicate event
            if len(self._seen) == self._seen.maxlen: self._seen_set.discard(self._seen[0])
            self._seen.append(cs); self._seen_set.add(cs)
        if t == "user.text":
            text = (msg.get("text") or "").strip()
            if not text: return
            if self.active: await self._cancel_active("typed_input")
            self._cancel_task(self._endpoint); self._cancel_task(self._turn); self._cancel_task(self._hold)
            self._holding = False; self._prefix = ""; self.turn_id += 1
            if self.state in (S.PAL_SPEAKING, S.GENERATING_SPEECH, S.INTERRUPTED): await self._to(S.LISTENING, "typed")
            if await self._to(S.THINKING, "typed_input"): await self._respond(text)
        elif t == "barge_in":
            await self.barge_in(msg.get("response_id"), "client",
                                {"sentence_idx": msg.get("sentence_idx", 0), "sentence_played_ms": msg.get("sentence_played_ms", 0)})
        elif t == "playback.progress":
            if self.active and self.active.id == msg.get("response_id"):
                self.active.played = {"sentence_idx": msg.get("sentence_idx", 0), "sentence_played_ms": msg.get("sentence_played_ms", 0)}
        elif t == "playback.finished":
            if self.active and self.active.id == msg.get("response_id") and self.active.finished_sending:
                await self._complete(self.active)
        elif t == "mute": self.muted = bool(msg.get("muted"))
        elif t == "ping": await self.emit("pong", t=msg.get("t"))
        elif t == "session.end": await self.close("client_end")
        elif t in ("playback.started", "playback.stopped", "vad.speech_start", "vad.speech_end"): pass
        else: await self.emit("error", code="bad_event", retryable=False, detail=str(t))

    async def close(self, reason="closed"):
        if self.closed: return
        self.closed = True
        if self.active: self.active.token.cancel(reason); self._tomb.add(self.active.id)
        ts = [self._endpoint, self._turn, self._hold] + (self.active.tasks + [self.active.finish_timer] if self.active else [])
        for t in ts: self._cancel_task(t)
        await asyncio.gather(*[t for t in ts if t and t is not asyncio.current_task()], return_exceptions=True)
        self.active = None; self.state = S.SESSION_ENDED; self._utt = bytearray(); self.vad.reset()
        await self.emit("session.ended", reason=reason)
