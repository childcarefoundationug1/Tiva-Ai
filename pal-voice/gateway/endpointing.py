import re
_INCOMPLETE = {"and","but","or","so","because","if","when","then","the","a","an","to","of","with","that",
               "which","um","uh","like","my","your","is","are","i","we","they","for","in","on","at","about"}
def looks_incomplete(text):
    t = text.strip().lower()
    if not t: return False
    if t.endswith((",", "-", "\u2026", "...", ";", ":")): return True
    words = re.findall(r"[a-z']+", t)
    return bool(words) and words[-1] in _INCOMPLETE and not t.endswith(("?", "!", "."))

def endpoint_wait_ms(cfg, utt_ms, median_pause_ms):
    w = cfg.endpoint_base_ms
    if median_pause_ms > 300: w += min(400, median_pause_ms - 300)   # slow speaker
    if utt_ms > 6000: w += 200                                          # long utterance
    return int(max(cfg.endpoint_min_ms, min(cfg.endpoint_max_ms, w)))
