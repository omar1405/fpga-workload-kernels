#!/usr/bin/env python3
"""Draw the README figures into docs/img/ and print the access-pattern table.

    python scripts/make_figures.py
    python scripts/make_figures.py --table     only print the Markdown table

traces.png   address against access number for one run of each kernel (from the models)
cycles.png   clocks against memory accesses for every regression case
             (docs/data/cycles.csv, a copy of build/cycles.csv from scripts/run_tests.py)
"""
import argparse
import csv
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from memtrace.format import from_cycles  # noqa: E402
from memtrace.stats import stats  # noqa: E402
from models import Memory, bfs, dijkstra, graph_image, grid, histogram, merge_sort, sort_inputs  # noqa: E402

OUT = ROOT / "docs" / "img"
BLUE, ORANGE, GREEN, PURPLE = "#257de0", "#f47230", "#00b894", "#8e5bd9"
INK, INK2, GRID = "#191919", "#666666", "#e6e6e6"
KERNELS = [("bfs", "BFS", BLUE), ("dijkstra", "Dijkstra", ORANGE), ("merge_sort", "Merge sort", GREEN),
           ("histogram", "Histogram", PURPLE)]


def runs():
    """(title, memory after the run, [(name, first address)] of its regions)."""
    out = []
    g = grid(12, 8)
    for kernel, title in (("bfs", "BFS, 12 x 8 grid"), ("dijkstra", "Dijkstra, 12 x 8 grid")):
        lay, image = graph_image(g, kernel)
        mem = Memory(lay.addr_w(), 32, image)
        (bfs if kernel == "bfs" else dijkstra)(mem, g.n, 0, lay)
        regions = [("row", lay.row), ("col", lay.col)]
        if kernel == "dijkstra":
            regions += [("weight", lay.wgt), ("distance", lay.out), ("heap", lay.work)]
        else:
            regions += [("level", lay.out), ("queue", lay.work), ("visited", lay.vis)]
        out.append((title, mem, regions))
    keys = sort_inputs("random", 256)
    mem = Memory(10, 32, keys)
    merge_sort(mem, 256)
    out.append(("Merge sort, 256 keys", mem, [("lower half", 0), ("upper half", 512)]))
    import random
    rng = random.Random(4)
    mem = Memory(8, 32)
    histogram(mem, [min(255, int(rng.gauss(128, 30)) & 255) for _ in range(1024)], 8)
    out.append(("Histogram, 1,024 values in 256 bins", mem, [("counters", 0)]))
    return out


def style(ax):
    ax.grid(True, color=GRID, lw=0.8)
    ax.set_axisbelow(True)
    for side in ("top", "right"):
        ax.spines[side].set_visible(False)
    ax.tick_params(colors=INK2, labelsize=8)


def traces_figure(all_runs):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    fig, axs = plt.subplots(2, 2, figsize=(12, 7.2))
    for ax, (title, mem, regions) in zip(axs.flat, all_runs):
        rd = [(i, a) for i, (we, a, _) in enumerate(mem.log) if not we]
        wr = [(i, a) for i, (we, a, _) in enumerate(mem.log) if we]
        ax.scatter(*zip(*rd), s=3, color=BLUE, linewidths=0, label=f"read ({len(rd):,})")
        ax.scatter(*zip(*wr), s=3, color=ORANGE, linewidths=0, label=f"write ({len(wr):,})")
        ax.set_yticks([a for _, a in regions])
        ax.set_yticklabels([f"{n}  {a}" for n, a in regions], fontsize=8)
        ax.set_xlabel("access number", color=INK2, fontsize=9)
        ax.set_title(title, loc="left", fontsize=10, color=INK)
        ax.legend(fontsize=8, frameon=False, markerscale=3, loc="upper left", bbox_to_anchor=(1.0, 1.0))
        style(ax)
    fig.suptitle("Address against access number. The y ticks are the first address of each region.",
                 x=0.01, ha="left", fontsize=10, color=INK2)
    fig.tight_layout(rect=(0, 0, 1, 0.96))
    fig.savefig(OUT / "traces.png", dpi=150)
    plt.close(fig)


def cycles_figure():
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    rows = list(csv.DictReader(open(ROOT / "docs" / "data" / "cycles.csv")))
    fig, ax = plt.subplots(figsize=(7.6, 4.6))
    ratios = {}
    for key, label, col in KERNELS:
        pts = [(int(r["accesses"]), int(r["cycles"])) for r in rows if r["kernel"] == key
               and int(r["accesses"]) >= 100 and not r["case"].endswith(("_s100", "_s200"))]
        big = max(pts)
        ratios[key] = big[1] / big[0]
        ax.scatter(*zip(*pts), s=14, color=col, linewidths=0, alpha=0.8,
                   label=f"{label}: {ratios[key]:.2f} clocks per access in its largest run")
    ax.legend(fontsize=8, frameon=False, loc="upper left")
    ax.set_xscale("log")
    ax.set_yscale("log")
    ax.set_xlabel("memory accesses of the run", color=INK2, fontsize=9)
    ax.set_ylabel("clocks from start to done", color=INK2, fontsize=9)
    ax.set_title("Clocks against memory accesses, regression cases with 100 accesses or more, input never stalled",
                 loc="left", fontsize=10, color=INK)
    style(ax)
    fig.tight_layout()
    fig.savefig(OUT / "cycles.png", dpi=150)
    plt.close(fig)
    return ratios


def table(all_runs) -> str:
    out = ["| Run | Accesses | Writes | Distinct addresses | Next address = previous + 1 |",
           "|---|---:|---:|---:|---:|"]
    for title, mem, _ in all_runs:
        s = stats(from_cycles([(i, we, a, d) for i, (we, a, d) in enumerate(mem.log)], mem.addr_w, mem.data_w))
        out.append(f"| {title} | {s.accesses:,} | {100 * s.write_fraction:.0f}% | {s.footprint:,} | "
                   f"{100 * s.sequential_fraction:.0f}% |")
    return "\n".join(out)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--table", action="store_true")
    a = ap.parse_args()
    all_runs = runs()
    if not a.table:
        OUT.mkdir(parents=True, exist_ok=True)
        traces_figure(all_runs)
        for k, v in cycles_figure().items():
            print(f"{k}: {v:.3f} clocks per access in its largest case")
    print(table(all_runs))
    return 0


if __name__ == "__main__":
    sys.exit(main())
