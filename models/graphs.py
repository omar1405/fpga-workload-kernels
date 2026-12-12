"""Graphs in compressed sparse row (CSR) form and where they sit in memory.

A graph of V nodes and E directed edges is three arrays:
    row[0 .. V]     row[u] .. row[u+1]-1 are the edges that leave node u
    col[0 .. E-1]   destination node of each edge
    wgt[0 .. E-1]   weight of each edge (Dijkstra only)
Every generator is a pure function of its arguments.
"""
from __future__ import annotations

import random
from dataclasses import dataclass
from typing import List, Tuple


@dataclass(frozen=True)
class Graph:
    n: int
    row: Tuple[int, ...]
    col: Tuple[int, ...]
    wgt: Tuple[int, ...]

    @property
    def edges(self) -> int:
        return len(self.col)


def from_edges(n: int, edges: List[Tuple[int, int, int]]) -> Graph:
    """Edges (u, v, weight) in any order; kept in the given order inside each row."""
    rows = [[] for _ in range(n)]
    for u, v, w in edges:
        rows[u].append((v, w))
    row, col, wgt = [0], [], []
    for r in rows:
        col += [v for v, _ in r]
        wgt += [w for _, w in r]
        row.append(len(col))
    return Graph(n, tuple(row), tuple(col), tuple(wgt))


def random_sparse(n: int, degree: int = 4, seed: int = 1, max_weight: int = 100) -> Graph:
    """About `degree` edges leave each node, to random nodes. May be disconnected."""
    rng = random.Random(f"sparse-{n}-{degree}-{seed}")
    edges = []
    for u in range(n):
        for _ in range(rng.randint(0, 2 * degree)):
            edges.append((u, rng.randrange(n), rng.randint(1, max_weight)))
    return from_edges(n, edges)


def grid(width: int, height: int, seed: int = 1, max_weight: int = 9) -> Graph:
    """A 4-connected grid with edges in both directions."""
    rng = random.Random(f"grid-{width}-{height}-{seed}")
    edges = []
    for y in range(height):
        for x in range(width):
            u = y * width + x
            for dx, dy in ((1, 0), (0, 1), (-1, 0), (0, -1)):
                if 0 <= x + dx < width and 0 <= y + dy < height:
                    edges.append((u, (y + dy) * width + x + dx, rng.randint(1, max_weight)))
    return from_edges(width * height, edges)


def path(n: int, weight: int = 1) -> Graph:
    """0 -> 1 -> ... -> n-1: the deepest graph for its size."""
    return from_edges(n, [(u, u + 1, weight) for u in range(n - 1)])


def star(n: int, weight: int = 1) -> Graph:
    """Node 0 points at every other node: the widest graph for its size."""
    return from_edges(n, [(0, v, weight) for v in range(1, n)])


def two_islands(n: int, seed: int = 1) -> Graph:
    """Two random graphs with no edge between them."""
    rng = random.Random(f"islands-{n}-{seed}")
    half = max(1, n // 2)
    edges = []
    for u in range(n):
        lo, hi = (0, half) if u < half else (half, n)
        for _ in range(rng.randint(1, 4)):
            edges.append((u, rng.randrange(lo, hi), rng.randint(1, 50)))
    return from_edges(n, edges)


GRAPHS = {
    "single": lambda: from_edges(1, []),
    "self_loop": lambda: from_edges(1, [(0, 0, 3)]),
    "pair": lambda: from_edges(2, [(0, 1, 5), (1, 0, 2)]),
    "path_16": lambda: path(16, 3),
    "path_200": lambda: path(200, 7),
    "star_64": lambda: star(64, 2),
    "grid_8x8": lambda: grid(8, 8),
    "grid_24x16": lambda: grid(24, 16),
    "sparse_50": lambda: random_sparse(50, 3, 1),
    "sparse_300": lambda: random_sparse(300, 4, 2),
    "sparse_1000": lambda: random_sparse(1000, 4, 3),
    "dense_40": lambda: random_sparse(40, 20, 4),
    "islands_120": lambda: two_islands(120),
    "parallel_edges": lambda: from_edges(4, [(0, 1, 9), (0, 1, 2), (0, 1, 5), (1, 2, 1), (1, 2, 1), (2, 3, 4),
                                             (0, 3, 20), (3, 3, 1)]),
}


@dataclass(frozen=True)
class GraphLayout:
    """Base address of each region. `work` is the queue (BFS) or the heap (Dijkstra)."""
    row: int
    col: int
    wgt: int
    out: int
    work: int
    vis: int
    words: int

    def addr_w(self) -> int:
        return max(6, (self.words - 1).bit_length())       # the kernels need 6 or more


def layout(g: Graph, kernel: str) -> GraphLayout:
    row = 0
    col = row + g.n + 1
    wgt = col + g.edges
    out = wgt + (g.edges if kernel == "dijkstra" else 0)
    work = out + g.n
    work_words = 2 * (g.edges + 1) if kernel == "dijkstra" else g.n
    vis = work + work_words
    words = vis + ((g.n + 31) // 32 if kernel == "bfs" else 0)
    return GraphLayout(row, col, wgt, out, work, vis, max(1, words))


def graph_image(g: Graph, kernel: str):
    """(layout, initial memory image). Regions the kernel writes start as zero."""
    lay = layout(g, kernel)
    image = [0] * lay.words
    image[lay.row:lay.row + g.n + 1] = g.row
    image[lay.col:lay.col + g.edges] = g.col
    if kernel == "dijkstra":
        image[lay.wgt:lay.wgt + g.edges] = g.wgt
    return lay, image
