# gapbs (flex)

GAP benchmark sources with Sniper ROI magic. Called `gapbs_magic` in the lab tree and in older notes.

Modified copy of the GAP Benchmark Suite (https://github.com/sbeamer/gapbs, BSD 3-clause, Copyright (c) 2015 The
Regents of the University of California; see LICENSE.txt). Based on gapbs commit b5e3e19. Changed from upstream:
bc.cc, bfs.cc, pr_spmv.cc, reader.h (described below); added: pr_spmv_omp.cc, pr_spmv_omp_dyn.cc, sim_api.h. All other
files (headers, converter.cc) are unmodified upstream files. src/sim_api.h is copied from Sniper (MIT license, src/LICENSE.sim_api.txt).

Copies of gapbs/src/pr_spmv.cc and pr_spmv_omp.cc with Sniper ROI magic instructions (`SimRoiStart()` /
`SimRoiEnd()` from snipersim/include/sim_api.h, here src/sim_api.h) added next to the existing `std::fflush(stdout)`
ROI markers. gapbs/ itself is unchanged (existing traces and ROI offsets depend on its exact binaries).

Build (same flags as gapbs/, which reproduce gapbs/pr_spmv and gapbs/pr_spmv_omp byte for byte without the markers):
    g++ -std=c++11 -Wall -O3 src/pr_spmv.cc -o pr_spmv
    g++ -std=c++11 -Wall -O3 -fopenmp src/pr_spmv_omp.cc -o pr_spmv_omp

Trace / simulate with the ROI from the magic instructions instead of offsets:
    pin -t pin/pin/obj-intel64/gap_roi_tracer_mt.so -roiMagic 1 ...   (no -roiStart/-roiEnd)
    cachesim_multi --trace-format pin --pin-roi magic --pin-cmd "gapbs/pr_spmv_omp ..."

Also bfs.cc / bc.cc (2026-11-16) with the same markers next to gen_traces.sh's fflush ROI markers (bfs: the whole
traversal; bc: the backward sweep, trace iteration 0 with -roiOnce 1), built OpenMP:
    g++ -std=c++11 -Wall -O3 -fopenmp src/bfs.cc -o bfs_omp
    g++ -std=c++11 -Wall -O3 -fopenmp src/bc.cc -o bc_omp

2026-12-03: src/reader.h ReadSerializedGraph reads the whole .sg (out- and in-edges) before the first OpenMP region
(GenIndex). Unchanged gapbs read the in-edges after the out-edge GenIndex; under Sniper a thread inside read() is
STALLED, so on large directed graphs (cit-Patents, soc-LiveJournal1, dbpedia-link) the sleeping OpenMP workers + the
reading main thread made Sniper abort pre-ROI with "No threads running, no timeout. Application has deadlocked".
Pre-ROI code therefore no longer matches gapbs/ byte for byte (ROI code unchanged). Old binaries: prev_2026_11/.

2026-12-03: pr_spmv_omp_dyn = pr_spmv_omp with the ROI loop at schedule(dynamic, 16384) (as gapbs pr.cc / pr_spmv.cc)
instead of schedule(static); static puts all hubs of a low-id-hub ordering (dbpedia-link default) on thread 0.
    g++ -std=c++11 -Wall -O3 -fopenmp src/pr_spmv_omp_dyn.cc -o pr_spmv_omp_dyn

2026-12-07: cc.cc, cc_sv.cc, sssp.cc, pr.cc added from the lab's gapbs/ copies (upstream + the fflush ROI markers
the Pin trace scripts use), with SimRoiStart/SimRoiEnd next to those markers:
    cc_omp     (cc.cc, Afforest)      ROI = whole Afforest: sampling rounds, remaining links, final compress
    cc_sv_omp  (cc_sv.cc)             ROI = the Shiloach-Vishkin loop. Keeps the lab trace setting: stops after
                                      ONE iteration (bounds the ROI), so components are not final and -v FAILS
    sssp_omp   (sssp.cc, delta-step)  ROI = the bucket loop inside the parallel region; the markers are under
                                      `#pragma omp single` so only one thread enters/leaves the ROI. Needs a
                                      weighted graph (.wsg) or -g/-u (weights generated)
    pr_omp     (pr.cc, pull Gauss-Seidel) ROI = one PageRank iteration (markers inside the iteration loop)

## All Sniper-ROI binaries (build.sh gapbs; always run with -n 1, and -i 1 for pr*/bc)

| binary          | source             | ROI                                                        |
|-----------------|--------------------|------------------------------------------------------------|
| pr_spmv_omp_dyn | pr_spmv_omp_dyn.cc | one SpMV PageRank iteration, schedule(dynamic,16384) (use for multi-core pr_spmv) |
| pr_spmv_omp     | pr_spmv_omp.cc     | same, schedule(static)                                     |
| pr_spmv         | pr_spmv.cc         | same, serial build                                         |
| pr_omp          | pr.cc              | one pull Gauss-Seidel PageRank iteration                   |
| bfs_omp         | bfs.cc             | whole direction-optimizing traversal from one source       |
| bc_omp          | bc.cc              | backward (dependency) sweep of one source                  |
| cc_omp          | cc.cc              | whole Afforest                                             |
| cc_sv_omp       | cc_sv.cc           | one Shiloach-Vishkin iteration (capped)                    |
| sssp_omp        | sssp.cc            | delta-stepping bucket loop from one source (.wsg input)    |
