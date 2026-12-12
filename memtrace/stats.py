"""Access-pattern statistics of a trace: what is touched, when and in what order.

The statistics look at addresses, directions and timing only. Stored values are
not analysed.
"""
from __future__ import annotations

from collections import Counter
from dataclasses import dataclass, field

from .format import Trace


@dataclass
class Stats:
    records: int = 0
    accesses: int = 0
    reads: int = 0
    writes: int = 0
    gaps: int = 0
    cycles: int = 0                 # clocks from the first access to the last, inclusive
    footprint: int = 0              # distinct addresses
    footprint_read: int = 0
    footprint_written: int = 0
    min_addr: int = 0
    max_addr: int = 0
    strides: Counter = field(default_factory=Counter)       # addr[i] - addr[i-1] -> count
    reuse: Counter = field(default_factory=Counter)         # reuse distance -> count
    first_touches: int = 0                                  # accesses to an address not seen before
    window: int = 0
    per_window: list = field(default_factory=list)          # accesses in each window of `window` clocks

    @property
    def write_fraction(self) -> float:
        return self.writes / self.accesses if self.accesses else 0.0

    @property
    def accesses_per_clock(self) -> float:
        return self.accesses / self.cycles if self.cycles else 0.0

    @property
    def sequential_fraction(self) -> float:
        """Share of accesses whose address is the previous address plus one."""
        n = sum(self.strides.values())
        return self.strides.get(1, 0) / n if n else 0.0


class _Fenwick:
    def __init__(self, n):
        self.n, self.t = n, [0] * (n + 1)

    def add(self, i, v):
        i += 1
        while i <= self.n:
            self.t[i] += v
            i += i & -i

    def prefix(self, i):
        """Sum of positions 0..i-1."""
        s = 0
        while i > 0:
            s += self.t[i]
            i -= i & -i
        return s


def reuse_distances(addrs):
    """For every access: the number of distinct other addresses touched since the
    previous access to the same address, or None for the first touch."""
    tree, last, out = _Fenwick(len(addrs)), {}, []
    for i, a in enumerate(addrs):
        j = last.get(a)
        if j is None:
            out.append(None)
        else:
            out.append(tree.prefix(i) - tree.prefix(j + 1))
            tree.add(j, -1)
        tree.add(i, 1)
        last[a] = i
    return out


def stats(trace: Trace, window: int = 256) -> Stats:
    s = Stats(records=len(trace.records), window=window)
    s.gaps = sum(1 for r in trace.records if r.gap)
    acc = list(trace.accesses())
    s.accesses = len(acc)
    if not acc:
        return s
    s.writes = sum(we for _, we, _, _ in acc)
    s.reads = s.accesses - s.writes
    s.cycles = acc[-1][0] - acc[0][0] + 1
    addrs = [a for _, _, a, _ in acc]
    s.footprint = len(set(addrs))
    s.footprint_read = len({a for _, we, a, _ in acc if not we})
    s.footprint_written = len({a for _, we, a, _ in acc if we})
    s.min_addr, s.max_addr = min(addrs), max(addrs)
    s.strides = Counter(b - a for a, b in zip(addrs, addrs[1:]))
    for d in reuse_distances(addrs):
        if d is None:
            s.first_touches += 1
        else:
            s.reuse[d] += 1
    t0 = acc[0][0]
    s.per_window = [0] * ((s.cycles + window - 1) // window)
    for c, _, _, _ in acc:
        s.per_window[(c - t0) // window] += 1
    return s


def log2_buckets(counter: Counter, signed: bool = False):
    """Group a histogram of integers into buckets 0, 1, 2-3, 4-7, ... Returns
    [(label, count)] in order; with signed=True negative values get their own
    buckets."""
    def bucket(v):
        m = abs(v)
        b = 0 if m == 0 else m.bit_length()
        return -b if (signed and v < 0) else b

    def label(b):
        m = abs(b)
        if m <= 1:
            return str(b)
        lo, hi = 1 << (m - 1), (1 << m) - 1
        return f"-{hi} to -{lo}" if b < 0 else f"{lo} to {hi}"

    grouped = Counter()
    for v, n in counter.items():
        grouped[bucket(v)] += n
    return [(label(b), grouped[b]) for b in sorted(grouped)]


def report(trace: Trace, window: int = 256) -> str:
    s = stats(trace, window)
    lines = [
        f"records            {s.records} ({s.accesses} accesses, {s.gaps} gap records)",
        f"reads / writes     {s.reads} / {s.writes} ({100 * s.write_fraction:.1f} % writes)",
        f"clocks             {s.cycles} ({s.accesses_per_clock:.3f} accesses per clock)",
        f"footprint          {s.footprint} addresses ({s.footprint_read} read, {s.footprint_written} written), "
        f"{s.min_addr:#x} to {s.max_addr:#x}",
        f"sequential         {100 * s.sequential_fraction:.1f} % of accesses follow the previous address",
        f"first touches      {s.first_touches}",
        "stride             " + ", ".join(f"[{k}] {n}" for k, n in log2_buckets(s.strides, signed=True)),
        "reuse distance     " + ", ".join(f"[{k}] {n}" for k, n in log2_buckets(s.reuse)),
    ]
    if s.per_window:
        lines.append(f"per {window} clocks     min {min(s.per_window)}, max {max(s.per_window)}, "
                     f"mean {sum(s.per_window) / len(s.per_window):.1f}")
    return "\n".join(lines)
