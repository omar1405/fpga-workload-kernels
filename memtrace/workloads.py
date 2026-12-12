"""Three small demo workloads that run on a TracedMemory. Fixed seeds."""
from __future__ import annotations

import random

from .traced import TracedMemory


def array_sum(n: int = 256, data_w: int = 32, seed: int = 1) -> TracedMemory:
    """Sum n values, then write the total after them: a sequential sweep."""
    rng = random.Random(seed)
    mem = TracedMemory(n + 1, data_w, init=[rng.randrange(1 << min(data_w, 16)) for _ in range(n)])
    total = 0
    for i in range(n):
        total += mem[i]
    mem[n] = total
    return mem


def binary_search(n: int = 1024, lookups: int = 64, data_w: int = 32, seed: int = 2) -> TracedMemory:
    """Look up keys in a sorted array: large strides that shrink. Two idle clocks
    after every access stand for the comparison, and ten separate the lookups."""
    rng = random.Random(seed)
    values = sorted(rng.sample(range(1 << min(data_w, 20)), n))
    mem = TracedMemory(n, data_w, init=values, cost=2)
    for _ in range(lookups):
        key = rng.choice(values) if rng.random() < 0.7 else rng.randrange(1 << min(data_w, 20))
        lo, hi = 0, n - 1
        while lo <= hi:
            mid = (lo + hi) // 2
            v = mem[mid]
            if v == key:
                break
            if v < key:
                lo = mid + 1
            else:
                hi = mid - 1
        mem.idle(10)
    return mem


def insertion_sort(n: int = 96, data_w: int = 16, seed: int = 3) -> TracedMemory:
    """Sort n values in place: reads and writes that stay close together."""
    rng = random.Random(seed)
    mem = TracedMemory(n, data_w, init=[rng.randrange(1 << data_w) for _ in range(n)])
    for i in range(1, n):
        key = mem[i]
        j = i - 1
        while j >= 0:
            v = mem[j]
            if v <= key:
                break
            mem[j + 1] = v
            j -= 1
        mem[j + 1] = key
    return mem


WORKLOADS = {"array_sum": array_sum, "binary_search": binary_search, "insertion_sort": insertion_sort}
