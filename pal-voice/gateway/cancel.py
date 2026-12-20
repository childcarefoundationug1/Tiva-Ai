class CancelToken:
    """Checked before every emit. Set once, never cleared."""
    __slots__ = ("cancelled", "reason")
    def __init__(self): self.cancelled = False; self.reason = None
    def cancel(self, reason="cancelled"):
        if not self.cancelled: self.cancelled = True; self.reason = reason
