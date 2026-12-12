#!/usr/bin/env python3
"""RTL regression: every kernel against its golden model.

    python scripts/run_tests.py            full run
    python scripts/run_tests.py --quick    short subset
    python scripts/run_tests.py --only NAME_SUBSTRING

For each case the memory after the run must equal the model's, word for word.
bfs and dijkstra have one memory port, and the recorded trace must also equal
the model's sequence of accesses (order, address, direction and data).
merge_sort and histogram have a read port and a write port; the write trace
must equal the model's writes, and the read trace is checked as described in
check_sort() and check_hist(). The clock counts go to build/cycles.csv.
"""
from __future__ import annotations

import argparse
import csv
import pathlib
import random
import re
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from memtrace.format import TraceError, read_memh  # noqa: E402
from models import GRAPHS, Memory, bfs, dijkstra, graph_image, histogram, merge_sort, sort_inputs  # noqa: E402
from models.graphs import from_edges, grid, path, random_sparse, star  # noqa: E402

BUILD = ROOT / "build" / "sim"
RTL = sorted((ROOT / "rtl").glob("*.v"))
DELTA_W = 8
_builds = {}
CYCLES = []          # (kernel, case, size, edges, cycles, accesses)


def compile_tb(tb: str, params: dict) -> pathlib.Path:
    key = (tb, tuple(sorted(params.items())))
    if key in _builds:
        return _builds[key]
    out = BUILD / f"{tb}_{len(_builds)}.vvp"
    cmd = ["iverilog", "-g2005", "-o", str(out)] + [f"-P{tb}.{k}={v}" for k, v in params.items()]
    cmd += [str(ROOT / "tb" / f"{tb}.v")] + [str(f) for f in RTL]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode or r.stderr.strip():
        raise RuntimeError(f"iverilog failed:\n{r.stdout}{r.stderr}")
    _builds[key] = out
    return out


def simulate(vvp: pathlib.Path, plusargs: dict):
    r = subprocess.run(["vvp", "-n", str(vvp)] + [f"+{k}={v}" for k, v in plusargs.items()],
                       capture_output=True, text=True)
    m = re.search(r"^RESULT (.*)$", r.stdout, re.M)
    if not m:
        return None, (r.stdout.strip()[-300:] + " " + r.stderr.strip()[-300:]).strip()
    return {k: int(v) for k, v in (kv.split("=") for kv in m.group(1).split())}, ""


def words_of(path: pathlib.Path):
    """Hex words of a dump; a word with x or z in it is None."""
    out = []
    for line in path.read_text().split():
        try:
            out.append(int(line, 16))
        except ValueError:
            out.append(None)
    return out


def write_hex(path: pathlib.Path, words, width: int = 8):
    path.write_text("".join(f"{w:0{width}x}\n" for w in words) or "0\n")


def first_diff(got, want, what):
    if got == want:
        return []
    i = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
    g = got[i] if i < len(got) else None
    w = want[i] if i < len(want) else None
    return [f"{what} differs at item {i} of {len(want)} (got {len(got)}): {g} != {w}"]


def trace_accesses(path: pathlib.Path, addr_w: int, data_w: int):
    return [(we, a, d) for _, we, a, d in read_memh(path, addr_w, data_w, DELTA_W).accesses()]


class Case:
    def __init__(self, name, fn):
        self.name, self.fn = name, fn


# ---- bfs and dijkstra -----------------------------------------------------------------------
def graph_case(kernel: str, name: str, g, src: int = 0, addr_w: int | None = None, data_w: int = 32):
    def run():
        d = BUILD / f"{kernel}_{name}"
        d.mkdir(parents=True, exist_ok=True)
        lay, image = graph_image(g, kernel)
        aw = addr_w or lay.addr_w()
        mem = Memory(aw, data_w, image)
        (bfs if kernel == "bfs" else dijkstra)(mem, g.n, src, lay)
        write_hex(d / "image.hex", image, (data_w + 3) // 4)
        vvp = compile_tb("tb_graph", {"KERNEL": 0 if kernel == "bfs" else 1, "AW": aw, "DW": data_w,
                                      "DELTA_W": DELTA_W})
        res, err = simulate(vvp, {"image": (d / "image.hex").as_posix(), "words": lay.words,
                                  "dump": (d / "dump.hex").as_posix(), "trace": (d / "trace.hex").as_posix(),
                                  "n": g.n, "src": src, "row": lay.row, "col": lay.col, "wgt": lay.wgt,
                                  "out": lay.out, "work": lay.work, "vis": lay.vis})
        if res is None:
            return [f"no result: {err}"]
        bad = first_diff(words_of(d / "dump.hex"), mem.words[:lay.words], "memory")
        if res["overflow"]:
            bad.append("the recorder dropped records")
        bad += first_diff(trace_accesses(d / "trace.hex", aw, data_w), mem.log, "trace")
        CYCLES.append((kernel, name, g.n, g.edges, res["cycles"], len(mem.log)))
        return bad
    return Case(f"{kernel}_{name}", run)


def graph_cases(quick: bool):
    out = []
    for kernel in ("bfs", "dijkstra"):
        for name, fn in GRAPHS.items():
            if quick and name in ("sparse_1000", "grid_24x16", "path_200"):
                continue
            g = fn()
            out.append(graph_case(kernel, name, g))
            if g.n > 2:
                out.append(graph_case(kernel, f"{name}_src_last", g, src=g.n - 1))
                if not quick:
                    out.append(graph_case(kernel, f"{name}_src_mid", g, src=g.n // 2))
        # a memory much larger than the graph, and the smallest that fits
        out.append(graph_case(kernel, "grid_8x8_aw16", grid(8, 8), addr_w=16))
        # sizes for the cycle-count figure
        for n in ((16, 64, 256) if quick else (16, 32, 64, 128, 256, 512, 1024, 2048)):
            out.append(graph_case(kernel, f"scale_sparse_{n}", random_sparse(n, 4, 7), src=0))
        for n in ((33,) if quick else (31, 32, 33, 64, 65)):          # bitmap word boundaries
            out.append(graph_case(kernel, f"star_{n}", star(n)))
            out.append(graph_case(kernel, f"path_{n}_from_mid", path(n), src=n // 2))
    # weights near the top of the range: distances must saturate, not wrap
    big = 0xFFFFFFFF
    out.append(graph_case("dijkstra", "saturate_path", path(6, 0x60000000)))
    out.append(graph_case("dijkstra", "saturate_max", from_edges(4, [(0, 1, big), (1, 2, 1), (0, 2, big - 1),
                                                                    (2, 3, 1), (0, 3, 5), (3, 1, big)])))
    out.append(graph_case("dijkstra", "zero_weights", from_edges(5, [(0, 1, 0), (1, 2, 0), (2, 0, 0), (2, 3, 0),
                                                                    (0, 4, 1), (3, 4, 0)])))
    out.append(graph_case("dijkstra", "many_stale", random_sparse(60, 12, 9, max_weight=1000)))
    out.append(graph_case("dijkstra", "equal_weights", random_sparse(80, 5, 11, max_weight=1)))
    return out


# ---- merge sort -------------------------------------------------------------------------------
def sort_case(name: str, keys, addr_w: int | None = None, data_w: int = 32):
    """Final image and write trace equal the model's. The RTL reads ahead, so the
    order of its reads depends on timing: each pass must read every key once."""
    def run():
        d = BUILD / f"sort_{name}"
        d.mkdir(parents=True, exist_ok=True)
        n = len(keys)
        aw = addr_w or max(2, (2 * max(n, 1) - 1).bit_length())
        size = 1 << aw
        # the testbench fills the words past the keys with this pattern
        image = list(keys) + [(((1 << data_w) - 1) ^ k) & ((1 << data_w) - 1) for k in range(n, size)]
        mem = Memory(aw, data_w, image)
        upper = merge_sort(mem, n)
        write_hex(d / "image.hex", keys, (data_w + 3) // 4)
        vvp = compile_tb("tb_sdp", {"KERNEL": 0, "AW": aw, "DW": data_w, "DELTA_W": DELTA_W})
        res, err = simulate(vvp, {"image": (d / "image.hex").as_posix(), "words": n, "n": n,
                                  "dump": (d / "dump.hex").as_posix(), "dump_words": size,
                                  "rd_trace": (d / "rd.hex").as_posix(), "wr_trace": (d / "wr.hex").as_posix()})
        if res is None:
            return [f"no result: {err}"]
        bad = first_diff(words_of(d / "dump.hex"), mem.words, "memory")
        if res["upper"] != upper:
            bad.append(f"sorted_upper is {res['upper']}, expected {upper}")
        half = size // 2
        if mem.words[upper * half:upper * half + n] != sorted(keys):
            bad.append("the model's result is not sorted")
        if res["overflow"]:
            bad.append("a recorder dropped records")
        wr = [(a, x) for _, a, x in trace_accesses(d / "wr.hex", aw, data_w)]
        bad += first_diff(wr, mem.writes, "write trace")
        rd = [(a, x) for _, a, x in trace_accesses(d / "rd.hex", aw, data_w)]
        bad += first_diff(sorted(rd), sorted(mem.reads), "set of reads")
        passes = len(mem.writes) // n if n else 0
        pairs = sum(-(-n // (2 << p)) for p in range(passes))
        expect = passes * n + 8 * pairs + 2 * passes + 4
        if n > 1 and not (len(mem.writes) <= res["cycles"] <= expect):
            bad.append(f"{res['cycles']} clocks for {passes} passes of {n} keys in {pairs} pairs, "
                       f"expected at most {expect}")
        CYCLES.append(("merge_sort", name, n, 0, res["cycles"], len(mem.log)))
        return bad
    return Case(f"sort_{name}", run)


def sort_cases(quick: bool):
    out = []
    kinds = ["random", "sorted", "reversed", "equal", "few_values", "extremes", "sawtooth"]
    sizes = [0, 1, 2, 3, 4, 5, 7, 8, 9, 31, 64, 100] if quick else \
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 16, 17, 31, 33, 64, 100, 255, 256, 257, 1000, 2048]
    for ki, kind in enumerate(kinds):
        for si, n in enumerate(sizes):
            if (quick and (ki + si) % 3) or (not quick and n > 300 and kind not in ("random", "sorted", "reversed")):
                continue
            out.append(sort_case(f"{kind}_{n}", sort_inputs(kind, n)))
    out.append(sort_case("full_memory", sort_inputs("random", 128), addr_w=8))       # n = half the memory
    out.append(sort_case("large_memory", sort_inputs("random", 50), addr_w=12))
    out.append(sort_case("w8_keys", sort_inputs("random", 200, 8), data_w=8))
    out.append(sort_case("w1_keys", sort_inputs("random", 77, 1), data_w=1))
    out.append(sort_case("w64_keys", sort_inputs("random", 90, 64), data_w=64))
    for n in ((16, 64, 256) if quick else (16, 32, 64, 128, 256, 512, 1024, 2048, 4096)):
        out.append(sort_case(f"scale_{n}", sort_inputs("random", n, seed=3)))
    return out


# ---- histogram ----------------------------------------------------------------------------------
def hist_case(name: str, values, bin_w: int, cnt_w: int = 32, stall: int = 0):
    """Final image and write trace equal the model's; the read addresses too. The
    data of a read can be older than the model's (see models.histogram)."""
    def run():
        d = BUILD / f"hist_{name}"
        d.mkdir(parents=True, exist_ok=True)
        mem = Memory(bin_w, cnt_w)
        histogram(mem, values, bin_w)
        write_hex(d / "values.hex", values, (bin_w + 3) // 4)
        vvp = compile_tb("tb_sdp", {"KERNEL": 1, "AW": bin_w, "DW": cnt_w, "DELTA_W": DELTA_W})
        res, err = simulate(vvp, {"values": (d / "values.hex").as_posix(), "n": len(values), "stall": stall,
                                  "dump": (d / "dump.hex").as_posix(), "dump_words": 1 << bin_w,
                                  "rd_trace": (d / "rd.hex").as_posix(), "wr_trace": (d / "wr.hex").as_posix()})
        if res is None:
            return [f"no result: {err}"]
        bad = first_diff(words_of(d / "dump.hex"), mem.words, "memory")
        if res["overflow"]:
            bad.append("a recorder dropped records")
        wr = [(a, x) for _, a, x in trace_accesses(d / "wr.hex", bin_w, cnt_w)]
        bad += first_diff(wr, mem.writes, "write trace")
        rd = [a for _, a, _ in trace_accesses(d / "rd.hex", bin_w, cnt_w)]
        bad += first_diff(rd, [a for a, _ in mem.reads], "read addresses")
        expect = (1 << bin_w) + len(values) + 4
        if stall == 0 and res["cycles"] != expect:
            bad.append(f"{res['cycles']} clocks, expected {expect} (one value per clock)")
        CYCLES.append(("histogram", name, len(values), 0, res["cycles"], len(mem.log)))
        return bad
    return Case(f"hist_{name}", run)


def hist_values(kind: str, n: int, bin_w: int, seed: int = 1):
    rng = random.Random(f"hist-{kind}-{n}-{bin_w}-{seed}")
    top = (1 << bin_w) - 1
    if kind == "uniform":
        return [rng.getrandbits(bin_w) for _ in range(n)]
    if kind == "same":                       # every value forwards from the one ahead
        return [rng.getrandbits(bin_w)] * n
    if kind == "two":                        # a, b, a, b: forwards from two ahead
        a, b = rng.getrandbits(bin_w), rng.getrandbits(bin_w)
        return [a if i % 2 == 0 else b for i in range(n)]
    if kind == "three":                      # a, b, c: the count is back in the RAM in time
        abc = [rng.getrandbits(bin_w) for _ in range(3)]
        return [abc[i % 3] for i in range(n)]
    if kind == "runs":                       # runs of 1 to 4 equal values
        out = []
        while len(out) < n:
            out += [rng.getrandbits(bin_w)] * rng.randint(1, 4)
        return out[:n]
    if kind == "edges":
        return [rng.choice([0, top, 1, top - 1]) for _ in range(n)]
    if kind == "ramp":
        return [i & top for i in range(n)]
    raise ValueError(kind)


def hist_cases(quick: bool):
    out = []
    kinds = ["uniform", "same", "two", "three", "runs", "edges", "ramp"]
    for bi, bin_w in enumerate((8,) if quick else (1, 4, 8, 10)):
        for ki, kind in enumerate(kinds):
            for si, stall in enumerate((0, 100, 200)):
                if quick and (ki + si) % 2:
                    continue
                n = 1500 if bin_w >= 8 else 300
                out.append(hist_case(f"b{bin_w}_{kind}_s{stall}", hist_values(kind, n, bin_w), bin_w, stall=stall))
    out.append(hist_case("one_value", [5], 4))
    out.append(hist_case("two_values", [5, 5], 4))
    for cnt_w, kind in ((4, "same"), (4, "two"), (3, "runs"), (1, "uniform"), (8, "same")):
        # narrow counters: the count must stop at all ones
        out.append(hist_case(f"saturate_c{cnt_w}_{kind}", hist_values(kind, 700, 3), 3, cnt_w=cnt_w,
                             stall=0 if kind != "runs" else 60))
    out.append(hist_case("b16_uniform", hist_values("uniform", 5000, 16), 16))
    for n in ((256, 4096) if quick else (256, 1024, 4096, 16384)):
        out.append(hist_case(f"scale_{n}", hist_values("uniform", n, 8, seed=2), 8))
    return out


def all_cases(quick: bool):
    return graph_cases(quick) + sort_cases(quick) + hist_cases(quick)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--quick", action="store_true")
    ap.add_argument("--only", default="")
    ap.add_argument("--failfast", action="store_true", help="stop at the first failure")
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()
    BUILD.mkdir(parents=True, exist_ok=True)
    todo = [c for c in all_cases(a.quick) if a.only in c.name]
    t0, failed, ran = time.time(), 0, 0
    for c in todo:
        ran += 1
        try:
            bad = c.fn()
        except TraceError as e:
            bad = [f"trace: {e}"]
        if bad:
            failed += 1
            print(f"FAIL {c.name}: " + "; ".join(bad), flush=True)
            if a.failfast:
                break
        elif a.verbose:
            print(f"ok   {c.name}", flush=True)
    with open(ROOT / "build" / "cycles.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["kernel", "case", "size", "edges", "cycles", "accesses"])
        w.writerows(CYCLES)
    print(f"{ran - failed}/{ran} cases passed, {sum(r[5] for r in CYCLES)} memory accesses checked, "
          f"{len(_builds)} testbench builds, {time.time() - t0:.0f} s")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
