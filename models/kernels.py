"""The four kernels, written access by access as the RTL performs them."""
from __future__ import annotations

import heapq
import random
from collections import deque

from .graphs import Graph, GraphLayout
from .memory import Memory

INF = 0xFFFFFFFF          # "not reached", for 32-bit words


# ---- breadth-first search --------------------------------------------------------------
def bfs(mem: Memory, n: int, src: int, lay: GraphLayout) -> None:
    """Level of every node from `src` into out[], INF where it is not reached.
    The queue and a visited bitmap (32 nodes per word) are in memory too."""
    inf = mem.mask
    for i in range(n):
        mem.w(lay.out + i, inf)
    for i in range((n + 31) // 32):
        mem.w(lay.vis + i, 0)
    if n == 0:
        return
    mem.w(lay.out + src, 0)
    mem.w(lay.vis + (src >> 5), 1 << (src & 31))
    mem.w(lay.work, src)
    head, tail = 0, 1
    while head < tail:
        u = mem.r(lay.work + head)
        head += 1
        level = mem.r(lay.out + u)
        e, end = mem.r(lay.row + u), mem.r(lay.row + u + 1)
        while e < end:
            v = mem.r(lay.col + e)
            e += 1
            word = mem.r(lay.vis + (v >> 5))
            if not (word >> (v & 31)) & 1:
                mem.w(lay.vis + (v >> 5), word | (1 << (v & 31)))
                mem.w(lay.out + v, (level + 1) & mem.mask)
                mem.w(lay.work + tail, v)
                tail += 1


def reference_bfs(g: Graph, src: int):
    """Levels by an independent textbook BFS (None where not reached)."""
    level = [None] * g.n
    if g.n:
        level[src] = 0
        q = deque([src])
        while q:
            u = q.popleft()
            for e in range(g.row[u], g.row[u + 1]):
                v = g.col[e]
                if level[v] is None:
                    level[v] = level[u] + 1
                    q.append(v)
    return level


# ---- Dijkstra ---------------------------------------------------------------------------
def dijkstra(mem: Memory, n: int, src: int, lay: GraphLayout) -> None:
    """Shortest distance of every node from `src` into out[], INF where it is not
    reached. Distances saturate at INF.

    The priority queue is a binary min-heap in memory, two words per entry (key,
    then node). There is no decrease-key: a shorter distance is pushed as a new
    entry, and an entry whose key is larger than the node's distance is dropped
    when it is popped (lazy deletion). A child moves up only when it is strictly
    smaller, and the left child wins a tie between children."""
    inf = mem.mask
    heap = lay.work
    size = 0

    def push(d, v):
        nonlocal size
        i = size
        size += 1
        while i > 0:
            p = (i - 1) >> 1
            kp = mem.r(heap + 2 * p)
            if kp <= d:
                break
            node = mem.r(heap + 2 * p + 1)
            mem.w(heap + 2 * i, kp)
            mem.w(heap + 2 * i + 1, node)
            i = p
        mem.w(heap + 2 * i, d)
        mem.w(heap + 2 * i + 1, v)

    for i in range(n):
        mem.w(lay.out + i, inf)
    if n == 0:
        return
    mem.w(lay.out + src, 0)
    push(0, src)
    while size > 0:
        d = mem.r(heap)
        u = mem.r(heap + 1)
        size -= 1
        if size > 0:
            kl = mem.r(heap + 2 * size)
            nl = mem.r(heap + 2 * size + 1)
            i = 0
            while True:
                c = 2 * i + 1
                if c >= size:
                    break
                kc = mem.r(heap + 2 * c)
                if c + 1 < size:
                    kr = mem.r(heap + 2 * (c + 1))
                    if kr < kc:
                        kc, c = kr, c + 1
                if kc >= kl:
                    break
                node = mem.r(heap + 2 * c + 1)
                mem.w(heap + 2 * i, kc)
                mem.w(heap + 2 * i + 1, node)
                i = c
            mem.w(heap + 2 * i, kl)
            mem.w(heap + 2 * i + 1, nl)
        if d > mem.r(lay.out + u):
            continue                                   # a stale entry
        e, end = mem.r(lay.row + u), mem.r(lay.row + u + 1)
        while e < end:
            v = mem.r(lay.col + e)
            w = mem.r(lay.wgt + e)
            e += 1
            nd = min(d + w, inf)
            if nd < mem.r(lay.out + v):
                mem.w(lay.out + v, nd)
                push(nd, v)


def reference_dijkstra(g: Graph, src: int, inf: int = INF):
    """Distances by an independent heapq Dijkstra with the same saturation."""
    dist = [inf] * g.n
    if g.n:
        dist[src] = 0
        pq = [(0, src)]
        while pq:
            d, u = heapq.heappop(pq)
            if d > dist[u]:
                continue
            for e in range(g.row[u], g.row[u + 1]):
                nd = min(d + g.wgt[e], inf)
                if nd < dist[g.col[e]]:
                    dist[g.col[e]] = nd
                    heapq.heappush(pq, (nd, g.col[e]))
    return dist


# ---- merge sort ---------------------------------------------------------------------------
def merge_sort(mem: Memory, n: int) -> int:
    """Bottom-up merge sort of n keys. The keys start in the lower half of the
    memory; each pass merges runs from one half into the other. Returns 1 when
    the sorted keys end in the upper half, else 0. Stable: of two equal keys the
    one from the left run goes first.

    The model reads each key when it writes it, so only its writes and its final
    image are compared with the RTL, which reads ahead."""
    half = 1 << (mem.addr_w - 1)
    src, width = 0, 1
    while width < n:
        dst = half - src
        for i in range(0, n, 2 * width):
            a, a_end = i, min(i + width, n)
            b, b_end = a_end, min(i + 2 * width, n)
            k = i
            while a < a_end or b < b_end:
                if b >= b_end or (a < a_end and mem.words[src + a] <= mem.words[src + b]):
                    mem.w(dst + k, mem.r(src + a))
                    a += 1
                else:
                    mem.w(dst + k, mem.r(src + b))
                    b += 1
                k += 1
        src, width = dst, 2 * width
    return 1 if src else 0


def sort_inputs(kind: str, n: int, data_w: int = 32, seed: int = 1):
    rng = random.Random(f"{kind}-{n}-{seed}")
    m = (1 << data_w) - 1
    if kind == "random":
        return [rng.getrandbits(data_w) for _ in range(n)]
    if kind == "sorted":
        return sorted(rng.getrandbits(data_w) for _ in range(n))
    if kind == "reversed":
        return sorted((rng.getrandbits(data_w) for _ in range(n)), reverse=True)
    if kind == "equal":
        return [rng.getrandbits(data_w)] * n
    if kind == "few_values":
        return [rng.randrange(4) for _ in range(n)]
    if kind == "extremes":
        return [rng.choice([0, m, 1, m - 1]) for _ in range(n)]
    if kind == "sawtooth":
        return [(i * 37) % 17 for i in range(n)]
    raise ValueError(kind)


# ---- histogram ------------------------------------------------------------------------------
def histogram(mem: Memory, values, bin_w: int) -> None:
    """Clear 2**bin_w counters, then count each value. Counters saturate.

    The RTL reads a counter before the two writes ahead of it have landed and
    forwards the newer count, so the data of its reads can be older than the
    model's. The read addresses, the writes and the final image are equal."""
    for i in range(1 << bin_w):
        mem.w(i, 0)
    for v in values:
        mem.w(v, min(mem.r(v) + 1, mem.mask))
