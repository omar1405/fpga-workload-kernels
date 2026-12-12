"""Golden models of the workload kernels, and generators for their inputs.

Each model works on a `Memory`, word for word, in the same order as the RTL.
The final memory image must equal the RTL's, and for the kernels with one
memory port the sequence of accesses must be equal too.
"""
from .graphs import GRAPHS, Graph, GraphLayout, graph_image, grid, path, random_sparse, star
from .kernels import (INF, bfs, dijkstra, histogram, merge_sort, reference_bfs, reference_dijkstra,
                      sort_inputs)
from .memory import Memory

__all__ = ["GRAPHS", "Graph", "GraphLayout", "INF", "Memory", "bfs", "dijkstra", "graph_image", "grid",
           "histogram", "merge_sort", "path", "random_sparse", "reference_bfs", "reference_dijkstra",
           "sort_inputs", "star"]
