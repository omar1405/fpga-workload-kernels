"""Behavioural model of rtl/mem_trace_player.v driving a RAM, and of what
rtl/mem_trace_recorder.v records on that port."""
from __future__ import annotations

from dataclasses import dataclass

from .format import Record, Trace, from_cycles


@dataclass
class PlayerResult:
    accesses: list            # (cycle, we, addr, data): data is what a read returned
    mismatch_count: int
    first_mismatch: tuple     # (addr, expected, actual) or None
    memory: list              # contents after the run
    end_cycle: int = 0        # first clock after the last record

    def recorded(self, addr_w: int, data_w: int, delta_w: int) -> Trace:
        """The trace a recorder on the same port produces. It starts at the first
        access, and it is stopped when the last record of the replay ends, so
        idle clocks after the last access appear as whole gap records only."""
        if not self.accesses:
            return Trace(addr_w, data_w, delta_w)
        t0 = self.accesses[0][0]
        trace = from_cycles([(c - t0, we, a, d) for c, we, a, d in self.accesses], addr_w, data_w, delta_w)
        tail = self.end_cycle - (self.accesses[-1][0] + 1)
        trace.records.extend([Record(trace.max_delta, gap=1)] * (tail // trace.max_delta))
        return trace


def play(trace: Trace, memory, timing: bool = True) -> PlayerResult:
    """Replay `trace` on a copy of `memory` (a list of words).

    timing=True keeps the recorded cycles. timing=False issues one record per
    clock, and a gap record takes one clock."""
    mem = list(memory)
    accesses, count, first = [], 0, None
    t = 0
    for r in trace.records:
        if timing:
            t += r.delta
        if r.gap:
            if not timing or r.delta == 0:
                t += 1
            continue
        if r.addr >= len(mem):
            raise IndexError(f"address {r.addr:#x} is outside the {len(mem)}-word memory")
        if r.we:
            mem[r.addr] = r.data
            accesses.append((t, 1, r.addr, r.data))
        else:
            actual = mem[r.addr]
            accesses.append((t, 0, r.addr, actual))
            if actual != r.data:
                count += 1
                if first is None:
                    first = (r.addr, r.data, actual)
        t += 1
    return PlayerResult(accesses, count, first, mem, t)


def recorded_trace(trace: Trace, memory, timing: bool = True) -> Trace:
    """Shortcut: what the recorder captures when the player replays `trace`."""
    return play(trace, memory, timing).recorded(trace.addr_w, trace.data_w, trace.delta_w)
