#!/usr/bin/env python3
"""Lint every block with Verilator (-Wall) over a set of parameter corners.

    python scripts/lint.py

Each block is linted with its default parameters, with corner values (minimum
sizes, non-power-of-two sizes, every mode), and with each configuration listed in
ppa/configs.txt. Exits non-zero on any warning or error.
"""
import os
import pathlib
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
RTL = sorted(str(p.relative_to(ROOT).as_posix()) for p in (ROOT / "rtl").glob("*.v"))

CASES = {
    "bfs": [{}, {"AW": 6, "DW": 32}, {"AW": 16, "DW": 32}, {"AW": 20, "DW": 64}],
    "dijkstra": [{}, {"AW": 6, "DW": 32}, {"AW": 16, "DW": 16}, {"AW": 20, "DW": 64}],
    "graph_top": [{}, {"KERNEL": 1}, {"KERNEL": 0, "AW": 6}, {"KERNEL": 1, "AW": 16, "DW": 48}],
    "merge_sort": [{}, {"AW": 2, "DW": 1}, {"AW": 16, "DW": 64}, {"AW": 9, "DW": 13}],
    "histogram": [{}, {"BIN_W": 1, "CNT_W": 1}, {"BIN_W": 16, "CNT_W": 24}, {"BIN_W": 5, "CNT_W": 64}],
    "sdp_top": [{}, {"KERNEL": 1, "AW": 8}, {"KERNEL": 0, "AW": 2, "DW": 1}, {"KERNEL": 1, "AW": 1, "DW": 1},
                {"KERNEL": 0, "AW": 14, "DW": 64}],
    "mem_trace_recorder": [{}, {"AW": 12, "DW": 32, "DELTA_W": 8, "FIFO_DEPTH": 16}],
    "sync_ram": [{}, {"AW": 14, "DW": 32}],
    "ram_sdp": [{}, {"DATA_W": 32, "ADDR_W": 14, "BYTE_W": 32}],
}


def ppa_cases():
    for line in (ROOT / "ppa" / "configs.txt").read_text().splitlines():
        parts = line.split()
        if not parts or parts[0].startswith("#"):
            continue
        params = {}
        if len(parts) > 3 and parts[3] != "-":
            params = dict(kv.split("=") for kv in parts[3].split(","))
        yield parts[1], params


def find_verilator():
    """(executable, environment). On Windows the `verilator` launcher is a Perl
    script, so call the binary directly and tell it where its files are."""
    env = dict(os.environ)
    exe = shutil.which("verilator")
    if os.name == "nt":
        exe = shutil.which("verilator_bin") or exe
        if exe and "VERILATOR_ROOT" not in env:
            env["VERILATOR_ROOT"] = str(pathlib.Path(exe).resolve().parents[1] / "share" / "verilator")
    if not exe:
        sys.exit("verilator not found on PATH")
    return exe, env


def main():
    exe, env = find_verilator()
    cases = [(top, p) for top, plist in CASES.items() for p in plist]
    if (ROOT / "ppa" / "configs.txt").exists():
        cases += list(ppa_cases())
    bad = 0
    for top, params in cases:
        cmd = [exe, "--lint-only", "-Wall", "--top-module", top]
        cmd += [f"-G{k}={v}" for k, v in params.items()] + RTL
        r = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True)
        msg = "\n".join(l for l in (r.stdout + r.stderr).splitlines() if not l.startswith("- "))
        if r.returncode != 0 or msg.strip():
            bad += 1
            print(f"[FAIL] {top} {params}\n{msg}")
    print(f"lint: {len(cases) - bad}/{len(cases)} parameter sets clean ({len(CASES)} modules)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
