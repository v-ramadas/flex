# Graph reorderers (IISWC'18)

`Randomizer/` and `HubSort/` hold the `graph-reorderer` tools from
[CMUAbstract/Graph-Reordering-IISWC18](https://github.com/CMUAbstract/Graph-Reordering-IISWC18) (commit 41b6208,
directory `GAP/`): `graph-reorderer.cc` and its headers only. Balaji and Lucia, "When is Graph Reordering an
Optimization?", IISWC 2018. MIT license (`LICENSE`, Copyright (c) 2018 Vignesh Balaji); the GAP-derived headers are
BSD 3-clause (`LICENSE.gapbs.txt`, the "LICENSE.txt" their headers refer to).

Local change, `HubSort/builder.h` only: `__gnu_parallel::sort` -> `std::sort` and `numThreads = 1` (instead of
`omp_get_max_threads()`), so the tool builds without OpenMP and the output is deterministic. Randomizer is
unmodified. Both are built without `-fopenmp` by `build.sh gapbs`.

Usage (as in `../prepare_graph.sh`): `graph-reorderer -f in.sg -l 0 -b out.sg`. `-l 0` = order by out-degree
(`-l 1`: in-degree). HubSort: hubs are vertices with degree > `-x` (default 1) x average degree; they get the lowest
ids in descending degree order, the other vertices keep their relative order.
