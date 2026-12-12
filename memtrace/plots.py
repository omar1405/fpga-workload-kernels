"""Plots of a trace: address against time, stride and reuse-distance histograms."""
from __future__ import annotations

from .format import Trace
from .stats import log2_buckets, stats

BLUE, ORANGE, GREEN = "#257de0", "#f47230", "#00b894"
INK, INK2, GRID = "#191919", "#666666", "#e6e6e6"


def _style(ax):
    ax.grid(True, color=GRID, lw=0.8)
    ax.set_axisbelow(True)
    for side in ("top", "right"):
        ax.spines[side].set_visible(False)
    ax.tick_params(colors=INK2, labelsize=8)


def plot_trace(trace: Trace, path, title: str = "") -> None:
    """One figure: address against time, then the two histograms."""
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    acc = list(trace.accesses())
    s = stats(trace)
    fig, axs = plt.subplots(1, 3, figsize=(12.5, 3.6), gridspec_kw={"width_ratios": [1.5, 1, 1]})
    ax = axs[0]
    rd = [(c, a) for c, we, a, _ in acc if not we]
    wr = [(c, a) for c, we, a, _ in acc if we]
    if rd:
        ax.scatter(*zip(*rd), s=5, color=BLUE, label=f"read ({len(rd)})", linewidths=0)
    if wr:
        ax.scatter(*zip(*wr), s=5, color=ORANGE, label=f"write ({len(wr)})", linewidths=0)
    ax.set_xlabel("clock", color=INK2, fontsize=9)
    ax.set_ylabel("address", color=INK2, fontsize=9)
    ax.set_title(title or "Address against time", loc="left", fontsize=10, color=INK)
    ax.legend(fontsize=8, frameon=False, markerscale=2.5)
    _style(ax)
    for ax, hist, name, col, signed in ((axs[1], s.strides, "Stride (address change)", GREEN, True),
                                        (axs[2], s.reuse, "Reuse distance (distinct addresses)", BLUE, False)):
        buckets = log2_buckets(hist, signed=signed)
        ax.bar(range(len(buckets)), [n for _, n in buckets], color=col, width=0.7)
        ax.set_xticks(range(len(buckets)))
        ax.set_xticklabels([k for k, _ in buckets], rotation=60, ha="right", fontsize=7)
        ax.set_ylabel("accesses", color=INK2, fontsize=9)
        ax.set_title(name, loc="left", fontsize=10, color=INK)
        _style(ax)
        ax.grid(False, axis="x")
    fig.tight_layout()
    fig.savefig(path, dpi=150)
    plt.close(fig)
