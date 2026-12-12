"""Trace records and the three file forms: binary, text and $readmemh.

Binary file, little-endian
--------------------------
    offset  size  field
    0       4     magic, the bytes "MTRC"
    4       2     version (1)
    6       1     addr_w   address width in bits, 1 to 64
    7       1     data_w   data width in bits, 1 to 255
    8       1     delta_w  delta width in bits, 2 to 32
    9       3     reserved, zero
    12      4     number of records
    16      ...   records

Each record is
    ceil(delta_w / 8) bytes   delta
    1 byte                    flags: bit 0 = write, bit 1 = gap, other bits zero
    ceil(addr_w / 8) bytes    address (zero in a gap record)
    ceil(data_w / 8) bytes    data (zero in a gap record)

Text file
---------
    # comment
    memtrace 1 addr_w=16 data_w=32 delta_w=8
    R +0 0x0010 0x0000002a      read:  delta, address, data
    W +3 0x0011 0x000000ff      write
    G +255                      gap

$readmemh file
--------------
One record per line as a hex word of 2 + delta_w + addr_w + data_w bits,
{gap, we, delta, addr, data}: the word on the record stream of the RTL. The
widths are not in the file, so the reader needs them.
"""
from __future__ import annotations

import pathlib
import struct
from dataclasses import dataclass, field

MAGIC = b"MTRC"
VERSION = 1
_HEADER = struct.Struct("<4sHBBB3xI")


class TraceError(ValueError):
    """A trace file or a trace is not valid."""


@dataclass(frozen=True)
class Record:
    delta: int
    we: int = 0
    addr: int = 0
    data: int = 0
    gap: int = 0


@dataclass
class Trace:
    addr_w: int
    data_w: int
    delta_w: int = 8
    records: list = field(default_factory=list)

    @property
    def rec_w(self) -> int:
        return 2 + self.delta_w + self.addr_w + self.data_w

    @property
    def max_delta(self) -> int:
        """Largest delta a record can hold; the delta of every gap the RTL emits."""
        return (1 << self.delta_w) - 1

    def accesses(self):
        """(cycle, we, addr, data) of every access, cycle 0 being the first clock."""
        t = 0
        for r in self.records:
            t += r.delta
            if not r.gap:
                yield t, r.we, r.addr, r.data
                t += 1

    def __len__(self):
        return len(self.records)

    def validate(self, canonical_form: bool = False) -> None:
        """Raise TraceError when a width or a field is out of range.

        canonical_form also requires what mem_trace_recorder produces: every gap
        has the largest delta and every access has a smaller one."""
        if not 1 <= self.addr_w <= 64:
            raise TraceError(f"addr_w {self.addr_w} is outside 1 to 64")
        if not 1 <= self.data_w <= 255:
            raise TraceError(f"data_w {self.data_w} is outside 1 to 255")
        if not 2 <= self.delta_w <= 32:
            raise TraceError(f"delta_w {self.delta_w} is outside 2 to 32")
        for i, r in enumerate(self.records):
            if not 0 <= r.delta <= self.max_delta:
                raise TraceError(f"record {i}: delta {r.delta} does not fit in {self.delta_w} bits")
            if r.gap:
                if r.delta == 0:
                    raise TraceError(f"record {i}: a gap needs a delta of 1 or more")
                if r.we or r.addr or r.data:
                    raise TraceError(f"record {i}: a gap record has no address, data or write flag")
                if canonical_form and r.delta != self.max_delta:
                    raise TraceError(f"record {i}: gap of {r.delta}, the recorder only emits {self.max_delta}")
            else:
                if r.we not in (0, 1):
                    raise TraceError(f"record {i}: we is {r.we}")
                if not 0 <= r.addr < (1 << self.addr_w):
                    raise TraceError(f"record {i}: address {r.addr:#x} does not fit in {self.addr_w} bits")
                if not 0 <= r.data < (1 << self.data_w):
                    raise TraceError(f"record {i}: data {r.data:#x} does not fit in {self.data_w} bits")
                if canonical_form and r.delta == self.max_delta:
                    raise TraceError(f"record {i}: an access with the largest delta; expected a gap first")


def from_cycles(accesses, addr_w: int, data_w: int, delta_w: int = 8) -> Trace:
    """Build a canonical trace from (cycle, we, addr, data) tuples in cycle order."""
    trace = Trace(addr_w, data_w, delta_w)
    top = trace.max_delta
    t = 0
    for cycle, we, addr, data in accesses:
        if cycle < t:
            raise TraceError(f"access at cycle {cycle} is not after the previous one")
        idle = cycle - t
        trace.records.extend([Record(top, gap=1)] * (idle // top))
        trace.records.append(Record(idle % top, int(we), addr, data))
        t = cycle + 1
    trace.validate(canonical_form=True)
    return trace


def canonical(trace: Trace, delta_w: int | None = None) -> Trace:
    """The same accesses at the same cycles, in the form the recorder emits."""
    return from_cycles(trace.accesses(), trace.addr_w, trace.data_w, delta_w or trace.delta_w)


# ---- binary ------------------------------------------------------------------------
def _nbytes(bits: int) -> int:
    return (bits + 7) // 8


def write_binary(trace: Trace, path) -> None:
    trace.validate()
    nd, na, nw = _nbytes(trace.delta_w), _nbytes(trace.addr_w), _nbytes(trace.data_w)
    out = bytearray(_HEADER.pack(MAGIC, VERSION, trace.addr_w, trace.data_w, trace.delta_w,
                                 len(trace.records)))
    for r in trace.records:
        out += r.delta.to_bytes(nd, "little")
        out.append(r.we | (r.gap << 1))
        out += r.addr.to_bytes(na, "little")
        out += r.data.to_bytes(nw, "little")
    pathlib.Path(path).write_bytes(bytes(out))


def read_binary(path) -> Trace:
    raw = pathlib.Path(path).read_bytes()
    if len(raw) < _HEADER.size:
        raise TraceError("file is shorter than the 16-byte header")
    magic, version, addr_w, data_w, delta_w, count = _HEADER.unpack_from(raw)
    if magic != MAGIC:
        raise TraceError(f"bad magic {magic!r}, expected {MAGIC!r}")
    if version != VERSION:
        raise TraceError(f"version {version} is not supported")
    trace = Trace(addr_w, data_w, delta_w)
    trace.validate()
    nd, na, nw = _nbytes(delta_w), _nbytes(addr_w), _nbytes(data_w)
    size = nd + 1 + na + nw
    if len(raw) != _HEADER.size + count * size:
        raise TraceError(f"file has {len(raw)} bytes, the header promises {_HEADER.size + count * size}")
    pos = _HEADER.size
    for i in range(count):
        delta = int.from_bytes(raw[pos:pos + nd], "little")
        flags = raw[pos + nd]
        if flags & ~3:
            raise TraceError(f"record {i}: reserved flag bits are set")
        addr = int.from_bytes(raw[pos + nd + 1:pos + nd + 1 + na], "little")
        data = int.from_bytes(raw[pos + nd + 1 + na:pos + size], "little")
        trace.records.append(Record(delta, flags & 1, addr, data, (flags >> 1) & 1))
        pos += size
    trace.validate()
    return trace


# ---- text ----------------------------------------------------------------------------
def write_text(trace: Trace, path) -> None:
    trace.validate()
    na, nw = (trace.addr_w + 3) // 4, (trace.data_w + 3) // 4
    lines = [f"memtrace {VERSION} addr_w={trace.addr_w} data_w={trace.data_w} delta_w={trace.delta_w}"]
    for r in trace.records:
        if r.gap:
            lines.append(f"G +{r.delta}")
        else:
            lines.append(f"{'W' if r.we else 'R'} +{r.delta} 0x{r.addr:0{na}x} 0x{r.data:0{nw}x}")
    pathlib.Path(path).write_text("\n".join(lines) + "\n")


def read_text(path) -> Trace:
    trace = None
    for n, line in enumerate(pathlib.Path(path).read_text().splitlines(), 1):
        line = line.split("#")[0].strip()
        if not line:
            continue
        parts = line.split()
        try:
            if trace is None:
                if parts[0] != "memtrace" or int(parts[1]) != VERSION:
                    raise TraceError(f"line {n}: expected 'memtrace {VERSION} ...'")
                kv = dict(p.split("=") for p in parts[2:])
                trace = Trace(int(kv["addr_w"]), int(kv["data_w"]), int(kv["delta_w"]))
            elif parts[0] == "G" and len(parts) == 2 and parts[1].startswith("+"):
                trace.records.append(Record(int(parts[1][1:]), gap=1))
            elif parts[0] in ("R", "W") and len(parts) == 4 and parts[1].startswith("+"):
                trace.records.append(Record(int(parts[1][1:]), int(parts[0] == "W"),
                                            int(parts[2], 16), int(parts[3], 16)))
            else:
                raise TraceError(f"line {n}: cannot read '{line}'")
        except (KeyError, ValueError, IndexError) as e:
            if isinstance(e, TraceError):
                raise
            raise TraceError(f"line {n}: cannot read '{line}'") from e
    if trace is None:
        raise TraceError("no header line")
    trace.validate()
    return trace


# ---- $readmemh -------------------------------------------------------------------------
def pack(trace: Trace, r: Record) -> int:
    """The record as the word on the RTL record stream."""
    word = (r.gap << 1) | r.we
    word = (word << trace.delta_w) | r.delta
    word = (word << trace.addr_w) | r.addr
    return (word << trace.data_w) | r.data


def unpack(trace: Trace, word: int) -> Record:
    data = word & ((1 << trace.data_w) - 1)
    word >>= trace.data_w
    addr = word & ((1 << trace.addr_w) - 1)
    word >>= trace.addr_w
    delta = word & ((1 << trace.delta_w) - 1)
    word >>= trace.delta_w
    return Record(delta, word & 1, addr, data, (word >> 1) & 1)


def write_memh(trace: Trace, path) -> None:
    trace.validate()
    digits = (trace.rec_w + 3) // 4
    pathlib.Path(path).write_text("".join(f"{pack(trace, r):0{digits}x}\n" for r in trace.records))


def read_memh(path, addr_w: int, data_w: int, delta_w: int = 8) -> Trace:
    trace = Trace(addr_w, data_w, delta_w)
    for n, line in enumerate(pathlib.Path(path).read_text().splitlines(), 1):
        line = line.split("//")[0].strip()
        if not line:
            continue
        try:
            word = int(line, 16)
        except ValueError as e:
            raise TraceError(f"line {n}: '{line}' is not a hex word") from e
        if word >> trace.rec_w:
            raise TraceError(f"line {n}: the word is wider than {trace.rec_w} bits")
        trace.records.append(unpack(trace, word))
    trace.validate()
    return trace


# ---- by file name --------------------------------------------------------------------------
def load(path, addr_w=None, data_w=None, delta_w=8) -> Trace:
    """Read a trace; the form follows the suffix (.mtr binary, .txt text, .hex/.mem $readmemh)."""
    suffix = pathlib.Path(path).suffix.lower()
    if suffix in (".hex", ".mem", ".memh"):
        if addr_w is None or data_w is None:
            raise TraceError("a $readmemh trace needs addr_w and data_w")
        return read_memh(path, addr_w, data_w, delta_w)
    if suffix == ".txt":
        return read_text(path)
    return read_binary(path)


def save(trace: Trace, path) -> None:
    suffix = pathlib.Path(path).suffix.lower()
    if suffix in (".hex", ".mem", ".memh"):
        write_memh(trace, path)
    elif suffix == ".txt":
        write_text(trace, path)
    else:
        write_binary(trace, path)
