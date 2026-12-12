"""memtrace: record, store, inspect and replay memory-access traces.

A trace is a list of records. An access record says: after `delta` idle clocks,
read or write `data` at `addr`. A gap record says: `delta` idle clocks passed.
The same records are produced by rtl/mem_trace_recorder.v and replayed by
rtl/mem_trace_player.v.
"""
from .format import (MAGIC, VERSION, Record, Trace, TraceError, canonical, from_cycles, read_binary,
                     read_memh, read_text, load, save, write_binary, write_memh, write_text)
from .model import PlayerResult, play, recorded_trace
from .stats import Stats, stats
from .traced import TracedMemory
from . import workloads

__version__ = "1.0.0"

__all__ = ["MAGIC", "VERSION", "Record", "Trace", "TraceError", "canonical", "from_cycles",
           "read_binary", "read_memh", "read_text", "load", "save", "write_binary", "write_memh",
           "write_text", "PlayerResult", "play", "recorded_trace", "Stats", "stats",
           "TracedMemory", "workloads"]
