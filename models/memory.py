"""A word memory that logs its accesses."""
from __future__ import annotations


class Memory:
    """2**addr_w words of data_w bits. `log` holds (we, addr, data) per access;
    for a read, data is the word that was read."""

    def __init__(self, addr_w: int, data_w: int = 32, image=None):
        self.addr_w, self.data_w = addr_w, data_w
        self.mask = (1 << data_w) - 1
        self.words = [0] * (1 << addr_w)
        for i, v in enumerate(image or []):
            self.words[i] = v & self.mask
        self.log = []

    def r(self, addr: int) -> int:
        v = self.words[addr]
        self.log.append((0, addr, v))
        return v

    def w(self, addr: int, value: int) -> None:
        if not 0 <= value <= self.mask:
            raise ValueError(f"value {value} does not fit in {self.data_w} bits")
        self.words[addr] = value
        self.log.append((1, addr, value))

    @property
    def reads(self):
        return [(a, d) for we, a, d in self.log if not we]

    @property
    def writes(self):
        return [(a, d) for we, a, d in self.log if we]
