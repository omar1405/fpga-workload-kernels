# Changelog

## 0.1.0

- Four kernels in Verilog-2001: breadth-first search, Dijkstra's shortest paths with a binary heap, bottom-up merge sort, histogram.
- `graph_top` and `sdp_top`: each kernel with its RAM, a host port and tap outputs for a trace recorder.
- Python golden models that make the same memory accesses in the same order.
- RTL regression against the models, unit tests, lint, synthesis check, figures, PPA flow.
