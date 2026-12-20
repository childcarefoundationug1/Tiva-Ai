import re
_ABBR = ("dr.", "mr.", "mrs.", "ms.", "e.g.", "i.e.", "vs.", "etc.")
class SentenceSegmenter:
    """Cuts a token stream into speakable units; long ones are split at a clause boundary."""
    def __init__(self, max_words=26): self.buf = ""; self.max_words = max_words
    def _pop(self):
        out = []
        while True:
            m = re.search(r"([.!?\u2026]+[\"')\]]*)(\s+)", self.buf)
            nl = self.buf.find("\n")
            if not m and nl < 0: break
            if nl >= 0 and (not m or nl < m.end()):
                s, self.buf = self.buf[:nl], self.buf[nl + 1:]
            else:
                s, rest = self.buf[:m.end(1)], self.buf[m.end():]
                if s.lower().endswith(_ABBR): break
                self.buf = rest
            if s.strip(): out.append(s.strip())
        if len(self.buf.split()) > self.max_words:
            j = max(self.buf.rfind(", "), self.buf.rfind("; "))
            if j > 20: out.append(self.buf[:j + 1].strip()); self.buf = self.buf[j + 2:]
        return out
    def feed(self, delta): self.buf += delta; return self._pop()
    def flush(self):
        out = self._pop(); s = self.buf.strip(); self.buf = ""
        if s: out.append(s)
        return out

class DeliveryController:
    """Maps a sentence to rate/pitch/pause within safe ranges (rate -15%..+15%, pause 150..800 ms)."""
    def __init__(self, user_rate_pct=0): self.user_rate_pct = user_rate_pct
    def plan(self, text, index):
        n = len(text.split()); rate = self.user_rate_pct
        if n > 22 or sum(c.isdigit() for c in text) > 6: rate -= 8
        elif n < 6: rate += 4
        rate = max(-15, min(15, rate))
        pause = 250 + (50 if text.rstrip().endswith("?") else 0) + (150 if n > 20 else 0)
        return {"rate": "%+d%%" % rate, "pitch": "+0Hz", "pause_after_ms": max(150, min(800, pause))}
