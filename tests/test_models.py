"""Golden models against independent references, and the properties the RTL tests rely on."""
import random

import pytest

from models import (GRAPHS, INF, Memory, bfs, dijkstra, graph_image, histogram, merge_sort, reference_bfs,
                    reference_dijkstra, sort_inputs)
from models.graphs import from_edges, grid, layout, path, random_sparse, star

KINDS = ["random", "sorted", "reversed", "equal", "few_values", "extremes", "sawtooth"]


def run_graph(kernel, g, src=0):
    lay, image = graph_image(g, kernel)
    mem = Memory(lay.addr_w(), 32, image)
    (bfs if kernel == "bfs" else dijkstra)(mem, g.n, src, lay)
    return lay, image, mem


@pytest.mark.parametrize("name", list(GRAPHS))
def test_bfs_levels(name):
    g = GRAPHS[name]()
    for src in {0, g.n // 2, g.n - 1}:
        lay, _, mem = run_graph("bfs", g, src)
        want = [INF if x is None else x for x in reference_bfs(g, src)]
        assert mem.words[lay.out:lay.out + g.n] == want


@pytest.mark.parametrize("name", list(GRAPHS))
def test_dijkstra_distances(name):
    g = GRAPHS[name]()
    for src in {0, g.n // 2, g.n - 1}:
        lay, _, mem = run_graph("dijkstra", g, src)
        assert mem.words[lay.out:lay.out + g.n] == reference_dijkstra(g, src)


@pytest.mark.parametrize("kernel", ["bfs", "dijkstra"])
def test_graph_kernels_leave_the_graph_alone(kernel):
    g = random_sparse(200, 4, 5)
    lay, image, mem = run_graph(kernel, g)
    graph_words = lay.out                       # row, col (and wgt) come first
    assert mem.words[:graph_words] == image[:graph_words]
    assert all(a >= graph_words for a, _ in mem.writes)
    assert all(a < lay.words for _, a, _ in mem.log)


def test_bfs_queue_and_bitmap():
    g = grid(6, 5)
    lay, _, mem = run_graph("bfs", g, 7)
    levels = reference_bfs(g, 7)
    queue = mem.words[lay.work:lay.work + g.n]
    assert sorted(queue) == list(range(g.n))                     # every node once
    assert [levels[u] for u in queue] == sorted(levels)          # in level order
    assert mem.words[lay.vis] == (1 << g.n) - 1                  # 30 nodes, one word


def test_bfs_unreached_nodes_keep_inf_and_a_clear_bit():
    g = from_edges(70, [(0, 1, 1), (1, 2, 1), (40, 41, 1)])
    lay, _, mem = run_graph("bfs", g)
    out = mem.words[lay.out:lay.out + 70]
    assert out[:3] == [0, 1, 2] and all(x == INF for x in out[3:])
    assert mem.words[lay.vis:lay.vis + 3] == [0b111, 0, 0]


def test_dijkstra_saturates():
    big = INF
    g = from_edges(4, [(0, 1, big), (1, 2, 1), (0, 2, big - 1), (2, 3, 1), (3, 1, 7)])
    lay, _, mem = run_graph("dijkstra", g)
    assert mem.words[lay.out:lay.out + 4] == [0, INF, big - 1, INF]
    g = path(6, 0x60000000)
    lay, _, mem = run_graph("dijkstra", g)
    assert mem.words[lay.out:lay.out + 6] == [0, 0x60000000, 0xC0000000, INF, INF, INF]


def test_dijkstra_heap_never_outgrows_its_region():
    for seed in range(5):
        g = random_sparse(120, 6, seed, max_weight=1000)
        lay, _, mem = run_graph("dijkstra", g)
        heap_addrs = [a for _, a, _ in mem.log if lay.work <= a]
        assert max(heap_addrs) < lay.work + 2 * (g.edges + 1)


def test_empty_graph():
    g = from_edges(0, [])
    for kernel in ("bfs", "dijkstra"):
        lay, _, mem = run_graph(kernel, g)
        assert mem.log == []


def test_layout_regions_do_not_overlap():
    g = random_sparse(33, 3, 1)
    for kernel in ("bfs", "dijkstra"):
        lay = layout(g, kernel)
        bounds = sorted({lay.row, lay.col, lay.wgt, lay.out, lay.work, lay.vis, lay.words})
        assert bounds[0] == 0 and bounds[-1] == lay.words
        assert lay.col - lay.row == g.n + 1
        assert lay.words <= 1 << lay.addr_w()


@pytest.mark.parametrize("kind", KINDS)
@pytest.mark.parametrize("n", [0, 1, 2, 3, 7, 8, 9, 100, 257])
def test_merge_sort(kind, n):
    keys = sort_inputs(kind, n)
    mem = Memory(max(2, (2 * max(n, 1) - 1).bit_length()), 32, keys)
    upper = merge_sort(mem, n)
    half = 1 << (mem.addr_w - 1)
    assert mem.words[upper * half:upper * half + n] == sorted(keys)
    passes = (n - 1).bit_length() if n > 1 else 0
    assert upper == passes % 2
    assert len(mem.writes) == passes * n


def test_merge_sort_is_stable():
    # keys carry their position in the low byte; sort by the high byte only is not
    # possible with a plain compare, so check stability on the order of writes
    keys = [3, 1, 3, 1, 2, 3, 1]
    mem = Memory(4, 32, keys)
    merge_sort(mem, len(keys))
    first_pass = mem.log[:4]
    assert first_pass == [(0, 1, 1), (1, 8 + 0, 1), (0, 0, 3), (1, 8 + 1, 3)]
    mem = Memory(3, 32, [5, 5])
    merge_sort(mem, 2)
    assert mem.reads == [(0, 5), (1, 5)]                 # the left key goes first on a tie


@pytest.mark.parametrize("bin_w,cnt_w", [(1, 8), (4, 32), (8, 32), (3, 2)])
def test_histogram(bin_w, cnt_w):
    rng = random.Random(bin_w * 100 + cnt_w)
    values = [rng.getrandbits(bin_w) for _ in range(500)]
    mem = Memory(bin_w, cnt_w, [7] * (1 << bin_w))
    histogram(mem, values, bin_w)
    top = (1 << cnt_w) - 1
    assert mem.words == [min(values.count(b), top) for b in range(1 << bin_w)]
    assert len(mem.writes) == (1 << bin_w) + len(values)
    assert [a for a, _ in mem.reads] == values


def test_generators_are_fixed():
    assert random_sparse(50, 3, 1) == random_sparse(50, 3, 1)
    assert random_sparse(50, 3, 1) != random_sparse(50, 3, 2)
    assert grid(3, 2).edges == 2 * (2 * 2 + 3 * 1)
    assert star(5).row == (0, 4, 4, 4, 4, 4)
    assert path(4).col == (1, 2, 3)
    assert sort_inputs("random", 20) == sort_inputs("random", 20)
    with pytest.raises(ValueError):
        sort_inputs("nope", 3)


def test_memory_checks_values():
    mem = Memory(4, 8)
    with pytest.raises(ValueError):
        mem.w(0, 256)
    mem.w(1, 255)
    assert mem.r(1) == 255 and mem.log == [(1, 1, 255), (0, 1, 255)]
