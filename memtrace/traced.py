"""TracedMemory: a list-like memory that logs every read and write."""
from __future__ import annotations

from .format import Trace, from_cycles


class TracedMemory:
    """A memory of `size` words. Every element read or write is one access.

        mem = TracedMemory(64, data_w=16, init=values)
        mem[3] = mem[2] + 1        # a read, then a write
        mem.idle(10)               # ten clocks without an access
        trace = mem.trace()

    Each access takes one clock of a logical cycle counter. `cost` adds idle
    clocks after every access, to model work the algorithm does between them.
    """

    def __init__(self, size: int, data_w: int = 32, init=None, cost: int = 0, addr_w: int | None = None):
        if size < 1:
            raise ValueError("size must be 1 or more")
        self.size, self.data_w, self.cost = size, data_w, cost
        self.addr_w = addr_w or max(1, (size - 1).bit_length())
        if size > (1 << self.addr_w):
            raise ValueError(f"{size} words do not fit in {self.addr_w} address bits")
        self._mask = (1 << data_w) - 1
        self._mem = [0] * size
        for i, v in enumerate(init or []):
            self._mem[i] = v & self._mask
        self.initial = list(self._mem)      # image to preload a RAM with
        self._log = []
        self.cycle = 0

    def __len__(self):
        return self.size

    def _index(self, i: int) -> int:
        if not isinstance(i, int):
            raise TypeError("TracedMemory takes integer indexes (one access per element)")
        if i < 0:
            i += self.size
        if not 0 <= i < self.size:
            raise IndexError("address out of range")
        return i

    def __getitem__(self, i):
        i = self._index(i)
        self._log.append((self.cycle, 0, i, self._mem[i]))
        self.cycle += 1 + self.cost
        return self._mem[i]

    def __setitem__(self, i, value):
        i = self._index(i)
        self._mem[i] = int(value) & self._mask
        self._log.append((self.cycle, 1, i, self._mem[i]))
        self.cycle += 1 + self.cost

    def idle(self, clocks: int) -> None:
        """Advance the cycle counter without an access."""
        if clocks < 0:
            raise ValueError("clocks must not be negative")
        self.cycle += clocks

    def contents(self) -> list:
        """Current contents, without logging."""
        return list(self._mem)

    def trace(self, delta_w: int = 8) -> Trace:
        return from_cycles(self._log, self.addr_w, self.data_w, delta_w)
