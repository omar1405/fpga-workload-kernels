"""Command line: python -m memtrace {demo,convert,stats,validate,plot} ..."""
from __future__ import annotations

import argparse
import pathlib
import sys

from . import __version__
from .format import TraceError, canonical, load, save
from .stats import report
from .workloads import WORKLOADS


def _load(a):
    return load(a.trace, a.addr_w, a.data_w, a.delta_w)


def cmd_demo(a) -> int:
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    for name, fn in WORKLOADS.items():
        mem = fn()
        trace = mem.trace(a.delta_w)
        for suffix in ("mtr", "txt", "hex"):
            save(trace, out / f"{name}.{suffix}")
        digits = (mem.data_w + 3) // 4
        (out / f"{name}.init.hex").write_text("".join(f"{v:0{digits}x}\n" for v in mem.initial))
        print(f"{name}: addr_w={trace.addr_w} data_w={trace.data_w} delta_w={trace.delta_w}")
        print("  " + report(trace).replace("\n", "\n  "))
    print(f"wrote {out}")
    return 0


def cmd_convert(a) -> int:
    trace = _load(a)
    if a.canonical:
        trace = canonical(trace, a.out_delta_w)
    save(trace, a.out)
    print(f"{a.out}: {len(trace)} records, addr_w={trace.addr_w} data_w={trace.data_w} delta_w={trace.delta_w}")
    return 0


def cmd_stats(a) -> int:
    print(report(_load(a), a.window))
    return 0


def cmd_validate(a) -> int:
    trace = _load(a)
    trace.validate(canonical_form=a.canonical)
    print(f"ok: {len(trace)} records")
    return 0


def cmd_plot(a) -> int:
    from .plots import plot_trace
    plot_trace(_load(a), a.out, pathlib.Path(a.trace).stem)
    print(f"wrote {a.out}")
    return 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="python -m memtrace", description=__doc__)
    ap.add_argument("--version", action="version", version=__version__)
    sub = ap.add_subparsers(dest="cmd", required=True)

    def trace_args(p):
        p.add_argument("trace", help=".mtr (binary), .txt (text) or .hex ($readmemh)")
        p.add_argument("--addr-w", type=int, help="address width of a .hex trace")
        p.add_argument("--data-w", type=int, help="data width of a .hex trace")
        p.add_argument("--delta-w", type=int, default=8, help="delta width of a .hex trace (default 8)")

    p = sub.add_parser("demo", help="write the three demo traces")
    p.add_argument("--out", default="build/demo")
    p.add_argument("--delta-w", type=int, default=8)
    p.set_defaults(fn=cmd_demo)
    p = sub.add_parser("convert", help="convert between the three file forms")
    trace_args(p)
    p.add_argument("out")
    p.add_argument("--canonical", action="store_true", help="rewrite gaps the way the recorder emits them")
    p.add_argument("--out-delta-w", type=int, help="with --canonical: delta width of the output")
    p.set_defaults(fn=cmd_convert)
    p = sub.add_parser("stats", help="access-pattern statistics")
    trace_args(p)
    p.add_argument("--window", type=int, default=256, help="clocks per activity window (default 256)")
    p.set_defaults(fn=cmd_stats)
    p = sub.add_parser("validate", help="check a trace file")
    trace_args(p)
    p.add_argument("--canonical", action="store_true", help="also require the recorder's gap form")
    p.set_defaults(fn=cmd_validate)
    p = sub.add_parser("plot", help="address-against-time and histogram plot")
    trace_args(p)
    p.add_argument("out", help="PNG file")
    p.set_defaults(fn=cmd_plot)

    a = ap.parse_args(argv)
    try:
        return a.fn(a)
    except (TraceError, OSError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
