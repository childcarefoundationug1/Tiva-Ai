"""Energy VAD on real PCM16 frames (signal detector only, not an AI model).
Adaptive noise floor; start/end hangover. Frame-count based, so deterministic."""
import array, collections, math

def rms(frame):
    a = array.array("h"); a.frombytes(frame[: len(frame) // 2 * 2])
    if not a: return 0.0
    return math.sqrt(sum(x * x for x in a) / len(a))

class EnergyVad:
    def __init__(self, sample_rate=16000, frame_ms=20, start_ms=120, end_ms=300,
                 preroll_ms=300, abs_min_rms=300.0, ratio=3.0):
        self.frame_ms = frame_ms; self.frame_bytes = sample_rate * frame_ms // 1000 * 2
        self.start_ms, self.end_ms = start_ms, end_ms
        self.abs_min, self.ratio = abs_min_rms, ratio
        self.pre = collections.deque(maxlen=max(1, preroll_ms // frame_ms))
        self.floor = 150.0; self.speaking = False; self.voiced = 0; self.silent = 0
        self.gap_frames = 0; self.pause_ms = 0; self._buf = bytearray()

    def frames(self, data):
        self._buf += data
        while len(self._buf) >= self.frame_bytes:
            f = bytes(self._buf[: self.frame_bytes]); del self._buf[: self.frame_bytes]; yield f

    def preroll_bytes(self): return b"".join(self.pre)
    def force_speaking(self): self.speaking = True; self.silent = 0
    def reset(self): self.speaking = False; self.voiced = self.silent = 0; self.pre.clear(); self._buf.clear()

    def push(self, frame):
        r = rms(frame); thr = max(self.abs_min, self.floor * self.ratio); voiced = r > thr
        self.pre.append(frame); ev = None
        if not self.speaking:
            self.gap_frames += 1
            if voiced: self.voiced += 1
            else:
                self.voiced = 0; self.floor = min(2000.0, 0.95 * self.floor + 0.05 * r)
            if self.voiced * self.frame_ms >= self.start_ms:
                self.speaking = True; self.silent = 0; ev = "speech_start"
                self.pause_ms = self.gap_frames * self.frame_ms; self.gap_frames = 0
        else:
            self.silent = 0 if voiced else self.silent + 1
            if self.silent * self.frame_ms >= self.end_ms:
                self.speaking = False; self.voiced = 0; ev = "speech_end"; self.gap_frames = 0
        return ev
