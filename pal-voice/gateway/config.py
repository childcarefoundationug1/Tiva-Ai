import os
from dataclasses import dataclass, field
def _f(n, d): return type(d)(os.environ.get(n, d))
@dataclass
class Config:
    voice: str = field(default_factory=lambda: os.environ.get("PAL_VOICE", "en-US-AriaNeural"))
    system_prompt: str = field(default_factory=lambda:
        "Voice transport only. TIVA supplies the assistant identity and instructions.")
    endpoint_base_ms: int = 600
    endpoint_min_ms: int = 350
    endpoint_max_ms: int = 2500
    extend_ms: int = 1200               # extra listening window if the transcript looks unfinished
    server_bargein_speaking: bool = False   # trust client AEC-gated barge_in while PAL speaks
    playback_finish_timeout_s: float = 90.0
    max_history: int = 24
    max_words: int = 26
    vad_start_ms: int = 120
    vad_end_ms: int = 300
