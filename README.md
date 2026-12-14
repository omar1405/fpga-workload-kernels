# fpga-workload-kernels

[![ci](https://github.com/omar1405/fpga-workload-kernels/actions/workflows/ci.yml/badge.svg)](https://github.com/omar1405/fpga-workload-kernels/actions/workflows/ci.yml)

Four memory-heavy kernels in synthesizable Verilog-2001, each with a Python golden model that makes the same memory accesses in the same order. Use them as a benchmark suite when you size a memory system on an FPGA: the access patterns range from fully sequential to pointer chasing.

| Kernel | Module | Memory | Access pattern | Speed |
|---|---|---|---|---|
| Breadth-first search | [`bfs`](rtl/bfs.v) | one port | CSR graph, queue, visited bitmap | 1.9 clocks per access |
| Shortest paths (Dijkstra) | [`dijkstra`](rtl/dijkstra.v) | one port | CSR graph, binary heap | 1.5 clocks per access |
| Merge sort | [`merge_sort`](rtl/merge_sort.v) | read port and write port | two sequential read streams, one write stream | one key per clock |
| Histogram | [`histogram`](rtl/histogram.v) | read port and write port | read-modify-write at random addresses | one value per clock |

![Address against access number for each kernel](docs/img/traces.png)

## What each kernel does

- **`bfs`** writes the level of every node reached from `src`. The graph is in compressed sparse row form (`row`, `col`). The kernel keeps its queue and a visited bitmap (32 nodes per word) in the same memory. Nodes that are not reached keep a level of all ones.
- **`dijkstra`** writes the distance of every node from `src` for non-negative edge weights. The heap holds two words per entry (key, node) and uses lazy insertion: a node can be in the heap more than once, and stale entries are dropped when they reach the top. Distances saturate at all ones.
- **`merge_sort`** sorts `n_keys` unsigned keys. Each pass merges runs from one half of the memory into the other half, and `sorted_upper` reports which half holds the result. The sort is stable. The kernel keeps two keys of each run in registers and reads one key ahead, so it writes one key per clock while both runs have keys.
- **`histogram`** clears 2^`BIN_W` counters, then counts one stream value per clock. A counter is read when its value arrives and written two clocks later. When the same value arrives again within those two clocks, the kernel forwards the pending count, so no count is lost. Counters saturate.

The graph kernels take the first address of every region as an input port, so you choose the memory layout. [`models/graphs.py`](models/graphs.py) builds a layout and the memory image for a graph.

## Wrapping a kernel with its memory

[`graph_top`](rtl/graph_top.v) (BFS or Dijkstra with a single-port RAM) and [`sdp_top`](rtl/sdp_top.v) (merge sort or histogram with a simple dual-port RAM) add two things:

- A host port that reaches the RAM while the kernel is idle. Use it to load the input and to read the result.
- Tap outputs that show every access on the RAM port. Connect them to [`mem_trace_recorder`](rtl/mem_trace_recorder.v) to capture the access trace in hardware. The testbenches do this, and that is how the regression compares the RTL's accesses with the model's.

```verilog
graph_top #(.KERNEL(0), .AW(12), .DW(32)) u_bfs (
    .clk(clk), .rst(rst), .start(start),
    .n_nodes(n_nodes), .src(src),
    .row_base(12'd0), .col_base(col_base), .wgt_base(12'd0),
    .out_base(out_base), .work_base(queue_base), .vis_base(vis_base),
    .busy(busy), .done(done), .cycles(cycles),
    .host_en(host_en), .host_we(host_we), .host_addr(host_addr),
    .host_wdata(host_wdata), .host_rdata(host_rdata),
    .tap_en(tap_en), .tap_we(tap_we), .tap_addr(tap_addr),
    .tap_wdata(tap_wdata), .tap_rdata(tap_rdata)
);
```

Pulse `start` for one clock. `done` pulses for one clock at the end, and `cycles` holds the number of clocks the run took.

## Access patterns

The table describes the addresses of one run of each kernel, as drawn in the figure above. The numbers come from the golden models through the statistics of the `memtrace` package.

| Run | Accesses | Writes | Distinct addresses | Next address = previous + 1 |
|---|---:|---:|---:|---:|
| BFS, 12 x 8 grid | 1,459 | 27% | 636 | 13% |
| Dijkstra, 12 x 8 grid | 4,243 | 32% | 923 | 27% |
| Merge sort, 256 keys | 4,096 | 50% | 512 | 0% |
| Histogram, 1,024 values in 256 bins | 2,304 | 56% | 256 | 12% |

- **BFS and Dijkstra** jump between regions on almost every access: a row pointer, then neighbours, then the level or distance of each neighbour, then the queue or heap.
- **Merge sort** reads two runs and writes one, all three in address order. Reads and writes alternate between the halves, so consecutive accesses are never one address apart, although each stream is sequential.
- **Histogram** sweeps the counters once to clear them, then reads and writes addresses chosen by the data.

## Speed

![Clocks against memory accesses](docs/img/cycles.png)

The graph kernels use one memory port with a read latency of one clock, and each read must return before the next address is known. BFS takes about 1.9 clocks per access and Dijkstra about 1.5. Merge sort and histogram use both ports in the same clock.

- **Merge sort** of N keys takes about N · ceil(log2 N) + 6.4 · N clocks: 4,096 keys take 75,238 clocks. Each pair of runs costs 6 to 8 clocks on top of its keys, so the early passes with short runs are the expensive ones.
- **Histogram** takes 2^`BIN_W` + N + 4 clocks for N values when the input never stalls.

## PPA

<!-- PPA-TABLE:BEGIN -->
| Config | Parameters | LUT | FF | BRAM | DSP | Fmax (MHz) | Dynamic power (mW) |
|---|---|--:|--:|--:|--:|--:|--:|
| `bfs_a10` | KERNEL=0, AW=10, DW=32 | 356 | 185 | 1 | 0 | 442 | 18 |
| `bfs_a14` | KERNEL=0, AW=14, DW=32 | 422 | 217 | 16 | 0 | 402 | 75 |
| `dijkstra_a10` | KERNEL=1, AW=10, DW=32 | 539 | 378 | 1 | 0 | 402 | 27 |
| `dijkstra_a14` | KERNEL=1, AW=14, DW=32 | 709 | 422 | 16 | 0 | 362 | 94 |
| `sort_a10` | KERNEL=0, AW=10, DW=32 | 316 | 305 | 1 | 0 | 478 | 14 |
| `sort_a14` | KERNEL=0, AW=14, DW=32 | 432 | 345 | 14.5 | 0 | 326 | 38 |
| `hist_b8` | KERNEL=1, AW=8, DW=32 | 140 | 130 | 0.5 | 0 | 450 | 11 |
| `hist_b12` | KERNEL=1, AW=12, DW=32 | 156 | 142 | 0 (+1 URAM) | 0 | 401 | 20 |

- **Vivado**: Vivado 2025.2, part `xczu7ev-ffvc1156-2-e` (ZCU104), out-of-context, placed and routed. Fmax is the lowest of three limits: the worst logic path, 1 / (clock period − WNS); the minimum clock period of the cells used, from the pulse-width checks of the timing report (637 MHz for a RAMB36, 600 MHz for an UltraRAM); and the 775 MHz limit of the clock buffer (DS925, speed grade -2), which an out-of-context run does not contain. BRAM counts RAMB36 tiles (a RAMB18 is 0.5); UltraRAM blocks are listed beside it.
- **Dynamic power** is Vivado's vectorless estimate at the constrained clock, so compare it between configurations, not against measurements.
- n/a means the run is missing or failed. Raw tool reports are not committed; the parsed CSV files are in [`ppa/results/`](ppa/results/).
<!-- PPA-TABLE:END -->

![LUTs, flip-flops and Fmax per configuration](docs/img/ppa.png)

The goal is 250 MHz or more, and all eight configurations reach it. Vivado gets a tighter 2.5 ns constraint, so that the reported Fmax is the limit of the design and not of the constraint. A 16,384-word memory spans 16 block RAMs, which Vivado chains through their cascade pins by default. [`sync_ram.v`](rtl/sync_ram.v) turns that off, which takes breadth-first search from 247 to 402 MHz and Dijkstra from 232 to 362 MHz. The cost is 1.5 more block RAMs and a higher power estimate.

## Verification

Each kernel has a Python model in [`models/`](models/) that works on a memory object word for word. The regression loads the same memory image into the RTL through the host port, runs the kernel with a trace recorder on the tap, and reads the memory back.

| Check | Result |
|---|---|
| Unit tests of the models (`pytest`) | 106 pass |
| RTL regression, full list (`scripts/run_tests.py`) | 371 of 371 cases, 1,632,106 memory accesses |
| RTL regression, quick list (`--quick`) | 112 of 112 cases |
| Verilator lint, `-Wall` (`scripts/lint.py`) | 39 of 39 parameter sets clean, 9 modules |

- **All kernels:** the memory after the run equals the model's, word for word.
- **BFS and Dijkstra:** the recorded trace equals the model's access list in order, address, direction and data.
- **Merge sort:** the write trace equals the model's writes in order. The RTL reads ahead, so the order of its reads depends on timing; the regression checks that the set of reads is equal.
- **Histogram:** the write trace and the read addresses equal the model's. The input is stalled at random in two thirds of the cases, and the cases without stalls check the clock count.
- The models are checked against separate textbook implementations of BFS and Dijkstra on 14 graphs, and against Python's `sorted` and a plain count.

The simulator is Icarus Verilog. The designs have not run on a board.

## Running it

You need Python 3.10 or later with `pytest` and `matplotlib`, Icarus Verilog and Verilator. `make synth` also needs Yosys.

```bash
make quick      # unit tests and the short RTL regression, about one minute
make test       # unit tests and the full RTL regression, about three minutes
make lint
make figures
```

To run one case and keep its files in `build/sim/`:

```bash
python scripts/run_tests.py --only bfs_grid_8x8 -v
```

## Repository layout

```
rtl/        kernels, tops, RAM models and the trace recorder
models/     golden models, graph generators, memory layouts
memtrace/   trace file formats and access statistics
tb/         testbenches of graph_top and sdp_top
scripts/    RTL regression, lint, synthesis check, figures, PPA report
tests/      unit tests of the models
ppa/        place-and-route flow and parsed results
docs/       figures and the clock counts behind them
```

## Limits

- The graph kernels need `AW` of 6 or more and `DW` of at least `AW`. `bfs` also needs `DW` of 32 or more, because its visited bitmap holds 32 nodes per word.
- `merge_sort` sorts at most 2^(`AW`−1) keys, because it uses the other half of the memory as its buffer.
- Dijkstra's heap region must hold two words for every edge plus two.
- Keys and weights are unsigned.

## License

MIT. See [LICENSE](LICENSE).
