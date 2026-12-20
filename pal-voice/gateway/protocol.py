"""Binary audio framing. WebSocket frames are already length-delimited, so no length field."""
import struct
VERSION = 1
T_UP_AUDIO = 0x01      # client -> gateway: PCM16 mono 16 kHz
T_DOWN_AUDIO = 0x81    # gateway -> client: encoded TTS audio (MP3 from Edge TTS)
F_SENT_FINAL = 1       # last chunk of a sentence
F_RESP_FINAL = 2       # last frame of a response
_UP = struct.Struct(">BBII")        # version, type, frame_seq, capture_ms
_DOWN = struct.Struct(">BBIHIB")    # version, type, response_id, sentence_idx, chunk_seq, flags

def pack_up(frame_seq, capture_ms, pcm):
    return _UP.pack(VERSION, T_UP_AUDIO, frame_seq, capture_ms & 0xFFFFFFFF) + pcm

def unpack_up(b):
    if len(b) < _UP.size: raise ValueError("short frame")
    v, t, seq, cap = _UP.unpack_from(b)
    if v != VERSION or t != T_UP_AUDIO: raise ValueError("bad header")
    return seq, cap, b[_UP.size:]

def pack_down(response_id, sentence_idx, chunk_seq, flags, payload):
    return _DOWN.pack(VERSION, T_DOWN_AUDIO, response_id, sentence_idx, chunk_seq, flags) + payload

def unpack_down(b):
    if len(b) < _DOWN.size: raise ValueError("short frame")
    v, t, rid, sidx, cseq, flags = _DOWN.unpack_from(b)
    if v != VERSION or t != T_DOWN_AUDIO: raise ValueError("bad header")
    return dict(response_id=rid, sentence_idx=sidx, chunk_seq=cseq, flags=flags), b[_DOWN.size:]
