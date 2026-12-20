import array, asyncio, math, unittest
from gateway.adapters.stubs import FakeLlm, FakeStt, FakeTts
from gateway.config import Config
from gateway.delivery import DeliveryController, SentenceSegmenter
from gateway.endpointing import endpoint_wait_ms, looks_incomplete
from gateway.protocol import pack_down, pack_up, unpack_down, unpack_up
from gateway.session import VoiceSession
from gateway.states import State as S, can_transition
from gateway.vad import EnergyVad

def tone(ms=20, amp=8000):
    n = 320 * ms // 20
    return array.array("h", [int(amp * math.sin(2 * math.pi * 440 * i / 16000)) for i in range(n)]).tobytes()
def silence(ms=20): return bytes(640 * ms // 20)

class Harness:
    def __init__(self, tts=None, llm=None, stt=None, **cfg):
        c = Config(endpoint_base_ms=40, endpoint_min_ms=20, endpoint_max_ms=200, extend_ms=120, playback_finish_timeout_s=5, **cfg)
        self.out = []
        async def sj(d): self.out.append(("j", d))
        async def sb(b): self.out.append(("b", b))
        self.tts = tts or FakeTts(); self.llm = llm or FakeLlm(); self.stt = stt or FakeStt("hello there.")
        self.s = VoiceSession("s1", sj, sb, self.stt, self.llm, self.tts, c); self.seq = 0
    def events(self, t): return [d for k, d in self.out if k == "j" and d["type"] == t]
    def audio(self): return [unpack_down(b)[0] for k, b in self.out if k == "b"]
    async def feed(self, data):
        self.seq += 1; await self.s.on_audio(self.seq, 0, data)
    async def speak(self, ms=400, then_silence=400):
        for _ in range(ms // 20): await self.feed(tone())
        for _ in range(then_silence // 20): await self.feed(silence())
    async def until(self, cond, timeout=3.0):
        end = asyncio.get_event_loop().time() + timeout
        while not cond():
            if asyncio.get_event_loop().time() > end: raise AssertionError("timeout; state=%s" % self.s.state)
            await asyncio.sleep(0.01)

class T(unittest.IsolatedAsyncioTestCase):
    def test_protocol_roundtrip(self):
        s, c, p = unpack_up(pack_up(7, 123, b"xyz")); self.assertEqual((s, c, p), (7, 123, b"xyz"))
        h, p = unpack_down(pack_down(4, 2, 9, 1, b"mp3")); self.assertEqual((h["response_id"], h["sentence_idx"], h["chunk_seq"], h["flags"], p), (4, 2, 9, 1, b"mp3"))
        with self.assertRaises(ValueError): unpack_up(b"\x09\x01" + bytes(20))

    def test_state_table(self):
        self.assertTrue(can_transition(S.PAL_SPEAKING, S.INTERRUPTED))
        self.assertFalse(can_transition(S.LISTENING, S.PAL_SPEAKING))
        self.assertFalse(can_transition(S.SESSION_ENDED, S.LISTENING))
        self.assertTrue(can_transition(S.PAL_SPEAKING, S.RECOVERING))

    def test_vad_noise_and_speech(self):
        v = EnergyVad(); ev = [v.push(f) for f in v.frames(tone(60) + silence(400))]   # 60 ms burst: rejected
        self.assertNotIn("speech_start", ev)
        v = EnergyVad(); ev = [v.push(f) for f in v.frames(tone(300) + silence(400))]
        self.assertEqual([e for e in ev if e], ["speech_start", "speech_end"])

    def test_endpointing(self):
        cfg = Config()
        self.assertTrue(looks_incomplete("I was thinking about")); self.assertTrue(looks_incomplete("well, and"))
        self.assertFalse(looks_incomplete("What time is it?"))
        a = endpoint_wait_ms(cfg, 1000, 0); b = endpoint_wait_ms(cfg, 1000, 900); c = endpoint_wait_ms(cfg, 9000, 900)
        self.assertLess(a, b); self.assertLess(b, c); self.assertLessEqual(c, cfg.endpoint_max_ms)

    def test_segmenter_and_delivery(self):
        s = SentenceSegmenter(); out = s.feed("Hello there. How are") + s.feed(" you? Dr. Smith ") + s.flush()
        self.assertEqual(out[:2], ["Hello there.", "How are you?"])
        d = DeliveryController().plan("word " * 25, 0); self.assertEqual(d["rate"], "-8%")
        self.assertTrue(150 <= d["pause_after_ms"] <= 800)

    async def test_full_voice_turn(self):
        h = Harness(); await h.s.start(); await h.speak()
        await h.until(lambda: h.events("response.done"))
        self.assertEqual(h.events("transcript.final")[0]["text"], "hello there.")
        rid = h.events("response.started")[0]["response_id"]
        self.assertTrue(h.audio() and all(a["response_id"] == rid for a in h.audio()))
        self.assertTrue(any(a["flags"] & 2 for a in h.audio()))
        self.assertEqual(h.s.state, S.PAL_SPEAKING)
        await h.s.handle_control({"type": "playback.finished", "response_id": rid})
        self.assertEqual(h.s.state, S.LISTENING); self.assertIsNone(h.s.active)
        await h.s.close()

    async def test_playback_timeout_does_not_save_unheard_response(self):
        h = Harness()
        h.s.cfg.playback_finish_timeout_s = 0.05
        await h.s.start()
        await h.s.handle_control({"type": "user.text", "text": "hello"})
        await h.until(lambda: h.events("response.done"))
        await h.until(lambda: h.s.active is None)

        cancelled = h.events("response.cancelled")
        self.assertEqual(len(cancelled), 1)
        self.assertEqual(cancelled[0]["reason"], "playback_timeout")
        self.assertEqual(cancelled[0]["spoken_text"], "")
        self.assertFalse(any(
            m["role"] == "assistant" for m in h.s.history
        ))
        self.assertEqual(h.s.state, S.LISTENING)
        await h.s.close()

    async def test_noise_does_not_trigger(self):
        h = Harness(); await h.s.start()
        for _ in range(3): await h.feed(tone(60) + silence(300))
        await asyncio.sleep(0.15); self.assertEqual(h.s.state, S.LISTENING); self.assertFalse(h.events("response.started"))

    async def test_incomplete_sentence_is_held_then_merged(self):
        h = Harness(stt=FakeStt("I was thinking about")); await h.s.start(); await h.speak()
        await h.until(lambda: h.s.state == S.USER_PAUSED and h.s._holding)
        h.stt.text = "going home."; await h.speak()                  # user continues inside the extension window
        await h.until(lambda: h.events("transcript.final"))
        self.assertEqual(h.events("transcript.final")[0]["text"], "I was thinking about going home.")
        await h.s.close()

    async def test_barge_in_no_leak(self):
        tts = FakeTts(chunks=60, delay=0.02); h = Harness(tts=tts, llm=FakeLlm(["First sentence here. ", "Second one follows. ", "Third."]))
        await h.s.start(); await h.speak()
        await h.until(lambda: len(h.audio()) >= 3)
        rid = h.events("response.started")[0]["response_id"]
        await h.s.handle_control({"type": "barge_in", "seq": 1, "response_id": rid, "sentence_idx": 0, "sentence_played_ms": 700})
        idx = len(h.out)
        cancelled = h.events("response.cancelled"); self.assertEqual(len(cancelled), 1)
        self.assertEqual(h.s.state, S.USER_SPEAKING)
        await asyncio.sleep(0.3)
        late = [unpack_down(b)[0] for k, b in h.out[idx:] if k == "b"]
        self.assertEqual(late, [])                                     # nothing from old response after cancel
        self.assertGreaterEqual(tts.closed, 1)
        self.assertIsNone(h.s.active)
        self.assertTrue(cancelled[0]["spoken_text"].startswith("First"))   # history truncated to what was heard
        assistant = [m for m in h.s.history if m["role"] == "assistant"]
        self.assertTrue(assistant and assistant[0]["content"] == cancelled[0]["spoken_text"])
        # duplicate barge_in is idempotent
        await h.s.handle_control({"type": "barge_in", "seq": 2, "response_id": rid}); self.assertEqual(len(h.events("response.cancelled")), 1)
        await h.s.handle_control({"type": "barge_in", "seq": 2, "response_id": rid})   # same seq: ignored
        # new turn gets a new id and only its own audio, with the interruption note in the prompt
        await h.s.handle_control({"type": "user.text", "text": "Actually, tell me a joke."})
        await h.until(lambda: len(h.events("response.started")) == 2)
        rid2 = h.events("response.started")[1]["response_id"]; self.assertNotEqual(rid, rid2)
        await h.until(lambda: any(unpack_down(b)[0]["response_id"] == rid2 for k, b in h.out[idx:] if k == "b"))
        self.assertTrue(all(unpack_down(b)[0]["response_id"] == rid2 for k, b in h.out[idx:] if k == "b"))
        self.assertTrue(any("interrupted after" in m["content"] for m in h.llm.last_messages if m["role"] == "system"))
        await h.s.close()

    async def test_user_speaks_while_generating(self):
        h = Harness(llm=FakeLlm(["Slow answer. "], delay=0.5)); await h.s.start(); await h.speak()
        await h.until(lambda: h.events("response.started")); self.assertEqual(h.s.state, S.THINKING)
        await h.speak(ms=300, then_silence=0)                          # speech arrives before any audio exists
        await h.until(lambda: h.events("response.cancelled"))
        self.assertEqual(h.audio(), []); self.assertEqual(h.s.state, S.USER_SPEAKING)
        await h.s.close()

    async def test_never_two_active_responses(self):
        h = Harness(tts=FakeTts(chunks=40, delay=0.02)); await h.s.start()
        await h.s.handle_control({"type": "user.text", "text": "one"}); await h.until(lambda: h.audio())
        await h.s.handle_control({"type": "user.text", "text": "two"})
        await h.until(lambda: len(h.events("response.started")) == 2)
        self.assertEqual(len(h.events("response.cancelled")), 1)
        self.assertEqual(h.s.active.id, 2)
        await h.s.close()

    async def test_close_during_playback_cleans_up(self):
        tts = FakeTts(chunks=100, delay=0.02); h = Harness(tts=tts); await h.s.start()
        await h.s.handle_control({"type": "user.text", "text": "hi"}); await h.until(lambda: h.audio())
        await h.s.close("test"); n = len(h.out); await asyncio.sleep(0.2)
        self.assertEqual(len(h.out), n); self.assertEqual(h.s.state, S.SESSION_ENDED); self.assertGreaterEqual(tts.closed, 1)

if __name__ == "__main__": unittest.main()
