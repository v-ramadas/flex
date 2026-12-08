# acache

Top-level repo for adaptive-cache experiments: the **Sniper** multicore simulator with **CacheSim** as its cache
hierarchy and DRAM model, running GAP graph workloads, built and run on CHTC (HTCondor).

Sniper simulates the cores. Its own caches and DRAM are replaced by CacheSim, which is built as a shared library
(`libcachesim_embed.so`) and loaded through `caching_protocol/type = cachesim`. The workloads are GAP benchmark
binaries with Sniper ROI magic instructions (`gapbs/`), reading `.sg` graph files.

```
run-sniper -> sniper (links libcachesim_embed.so) + SDE/Pin frontend -> gapbs/<app> -f <graph>.sg
                         \-> CacheSim configs (CacheSim/configs/*.yaml), Sniper configs (flex_snipersim/config/cs_*.cfg)
```

This repo holds no simulator code. It tracks the simulators as submodules (`build.sh` checks out the tip of each
branch listed below, not the commit recorded here, so flex needs no commit when a submodule moves) and provides the
build script and CHTC job files.

## Layout

| Path | What | Branch |
|---|---|---|
| `CacheSim/` | submodule [v-ramadas/CacheSim](https://github.com/v-ramadas/CacheSim): cache/DRAM simulator, built into `CacheSim/bin_lib/libcachesim_embed.so` | `multicore` |
| `flex_snipersim/` | submodule [v-ramadas/snipersim](https://github.com/v-ramadas/snipersim): Sniper 9.0 fork with the `cachesim` memory manager, MSHR model and `cs_*.cfg` configs | `cachesim-integration` |
| `ChampSim/` | submodule [v-ramadas/ChampSim](https://github.com/v-ramadas/ChampSim): build-only. CacheSim compiles its trace reader and links its vcpkg libs from `../ChampSim` | `adaptive-block-size` |
| `gapbs/src/` | GAP sources with Sniper ROI magic (modified copy of [gapbs](https://github.com/sbeamer/gapbs), BSD 3-clause); binaries are built by `build.sh gapbs` | |
| `graphs/` | graph inputs: `prepare_graph.sh` (edge list -> default/random/hubsort `.sg` + `.wsg`), `make_wsg.py`, the IISWC18 reorderers in `reorder/`, helper tools in `tools/`; built graphs land in `graphs/<G>/` (git-ignored) | |
| `download_graphs.sh` | downloads and builds every graph of the lab list that is missing from `graphs/` | |
| `build.sh` | builds the submodules in order and links Sniper against CacheSim | |
| `env.sh` | written by `build.sh`; source before `run-sniper` | |
| `chtc/` | Apptainer image definition and HTCondor jobs (image build, build, smoke test, batch runs) | |
| `CHTC_SNIPER_CACHESIM_SETUP.md` | full setup notes: configs, reference wall times, known pitfalls | |

## Prerequisites

Ubuntu 22.04 (gcc 11, Python 3.10, x86-64). The packages (same list as `chtc/sniper-cachesim.def`):

```bash
sudo apt-get install -y --no-install-recommends \
    build-essential cmake ninja-build ccache git ca-certificates curl wget zip unzip tar bzip2 xz-utils pkg-config \
    python3 python3-dev python3-venv python3-setuptools python3-wheel python3-numpy python3-yaml python3-pip \
    libboost-dev libsqlite3-dev zlib1g-dev libbz2-dev liblzma-dev libglib2.0-dev libpixman-1-dev libfdt-dev
```

CMake 3.x or 4.x: with CMake >= 4, `build.sh` sets `CMAKE_POLICY_VERSION_MINIMUM=3.5` (vcpkg's bzip2 port declares
an older minimum; export it yourself when running `vcpkg install` by hand).

The build needs internet access (vcpkg packages; SDE/Pin/XED unless `SNIPER_DEPS_CACHE` points at a copy of an
existing `flex_snipersim/deps_cache`). Running Sniper needs ptrace of child processes (Pin), so in a container check
that seccomp/`kernel.yama.ptrace_scope` allow it. On CHTC, build inside the container from `chtc/sniper-cachesim.def`,
not on the access point.

## Build

```bash
git clone --recurse-submodules https://github.com/v-ramadas/flex.git acache && cd acache
./build.sh                       # submodules champsim cachesim sniper gapbs env
./build.sh -j 16 cachesim sniper # or only some steps
```

The steps are:

| Step | Output |
|---|---|
| `submodules` | checks out the tip of each submodule's branch (`git submodule update --remote`) and ChampSim's `vcpkg` |
| `champsim` | `ChampSim/vcpkg_installed/` (fmt, CLI11, lzma, bz2, zlib) |
| `cachesim` | `CacheSim/bin_lib/libcachesim_embed.so`, `CacheSim/bin/cachesim_multi` |
| `sniper` | `flex_snipersim/lib/sniper`, linked against the `.so` above (checked with `ldd`) |
| `gapbs` | `gapbs/*` binaries: `pr_spmv_omp_dyn`, `pr_spmv_omp`, `pr_spmv`, `pr_omp`, `bfs_omp`, `bc_omp`, `cc_omp`, `cc_sv_omp`, `sssp_omp` (Sniper ROI markers; table in `gapbs/README.md`), `converter` |
| `env` | `env.sh` |

Logs go to `build_logs/<step>.log`. Building Sniper downloads SDE/Pin/XED unless `SNIPER_DEPS_CACHE` points at an
existing dependency cache, so it needs internet access.

### What `build.sh` runs (to rebuild one piece by hand)

```bash
ROOT=$PWD
# submodules: branch tips
git submodule update --init --remote CacheSim flex_snipersim ChampSim
git -C ChampSim submodule update --init vcpkg
# champsim: vcpkg libraries that CacheSim links (../ChampSim/vcpkg_installed)
(cd ChampSim && ./vcpkg/bootstrap-vcpkg.sh -disableMetrics && ./vcpkg/vcpkg install)
# cachesim: the library Sniper loads, plus the standalone simulator
(cd CacheSim && make -j BUILD=release BIN_DIR=bin_lib OBJ_DIR=obj_lib embed && make -j release)
# sniper: links CacheSim/bin_lib/libcachesim_embed.so
export SNIPER_DEPS_CACHE=$ROOT/flex_snipersim/deps_cache
(cd flex_snipersim && make -j TORCH=OFF RISCV=OFF \
    CMAKE_ARGS="-DCACHESIM_DIR=$ROOT/CacheSim -DCACHESIM_BIN_DIR=$ROOT/CacheSim/bin_lib")
LD_LIBRARY_PATH=$ROOT/CacheSim/bin_lib ldd $(readlink -f flex_snipersim/lib/sniper) | grep cachesim_embed
# gapbs: workloads + graph tools
cd gapbs
g++ -std=c++11 -Wall -O3 -fopenmp src/pr_spmv_omp_dyn.cc -o pr_spmv_omp_dyn   # also pr_spmv_omp, bfs_omp (bfs.cc),
g++ -std=c++11 -Wall -O3 src/converter.cc -o converter                       # bc_omp (bc.cc), pr_spmv (serial)
(cd ../graphs/reorder/Randomizer && g++ -std=c++11 -O3 -Wall graph-reorderer.cc -o graph-reorderer)
(cd ../graphs/reorder/HubSort    && g++ -std=c++11 -O3 -Wall graph-reorderer.cc -o graph-reorderer)
```

After rebuilding CacheSim alone, Sniper picks up the new `libcachesim_embed.so` at run time (no relink) as long as
the library's interface did not change.

## Graph inputs

The workloads read GAP serialized graphs (`.sg`; `sssp` reads weighted `.wsg`). Each graph comes in three vertex
orders: `default` (source ids), `random`, and `hubsort` (high-degree vertices first). `graphs/prepare_graph.sh`
builds all of them from an edge list or the GAP generator:

```bash
graphs/prepare_graph.sh <G> <source> <directed|undirected> [OUT]     # OUT defaults to graphs/
# -> OUT/<G>/<G>.{default,random,hubsort}.sg, <G>.{default,random,hubsort}.weighted.wsg (NO_WSG=1 skips), logs
```

`<source>` is `gen:"<converter args>"` (synthetic, always undirected), or an edge-list file or URL: `.el`, SNAP/KONECT
text (`#`/`%` comment lines skipped, first two columns used) or MatrixMarket `.mtx` (1-based), optionally `.gz`/`.bz2`.
Vertex ids are kept as in the source (no compaction), duplicate edges and self loops are removed by the converter.
The pipeline is gapbs `converter` (`-s` for undirected) -> IISWC18 `Randomizer -l 0` / `HubSort -l 0`
([CMUAbstract/Graph-Reordering-IISWC18](https://github.com/CMUAbstract/Graph-Reordering-IISWC18) 41b6208, MIT; HubSort
patched to `std::sort` and one thread, see `graphs/reorder/README.md`) -> `make_wsg.py --weight 1`. Everything runs on
one thread, so the output is deterministic.

### All lab graphs: `download_graphs.sh`

`./download_graphs.sh` holds the list of the 28 graphs in the lab's input directory (name, directed/undirected,
source) and builds every one that is missing from `graphs/<G>/` (a graph is present when its three `.sg` and three
`.wsg` files exist). Each missing graph is downloaded into `graphs/<G>/src/`, built with `prepare_graph.sh`, and the
download is deleted afterwards (`KEEP_SRC=1` keeps it). A failed graph is reported and skipped; rerunning the script
retries only what is still missing.

```bash
./download_graphs.sh -l                      # list: graph, kind, size, present/missing, source
./download_graphs.sh -n                      # dry run
./download_graphs.sh --max-gb 20             # build everything missing that is at most 20 GB
./download_graphs.sh -j 4 --max-gb 20        # 4 graphs at once (logs in graphs/<G>/download.log); mind RAM
./download_graphs.sh kron21 dbpedia-link     # only these
./download_graphs.sh -d /scratch/graphs      # another graph directory (default: graphs/)
NO_WSG=1 ./download_graphs.sh ...            # .sg only (no sssp inputs)
```

Sources: SuiteSparse `.mtx` (SNAP group: as-Skitter, cit-Patents, com-LiveJournal, com-Youtube, soc-LiveJournal1,
sx-stackoverflow, web-BerkStan, web-Google, wiki-topcats; LAW: hollywood-2009, in-2004, indochina-2004; DIMACS10:
hugebubbles-00020; GAP: twitter-rv = `GAP/GAP-twitter`, GAP's Twitter graph with the original ids), SNAP text (com-Orkut, soc-Pokec, wiki-Talk, higgs-twitter; friendster with ids compacted in
order by `graphs/tools/compact_ids`), KONECT (dbpedia-link, flickr-growth), OGB (ogbn-products), WebDataCommons
2012-08 (pld-arc, sd1-arc), and generated graphs (kron21 `-g 21`, kron25 `-g 25`,
urand25 `-u 25`, urand50M = `graphs/tools/gen_uniform 50000000 1000000000`).

All 28 together take about 690 GB; the five big ones (sd1-arc 149, friendster 133, twitter-rv 112, urand50M 74,
pld-arc 49 GB) are most of it, and their builds need tens of GB of RAM and hours. The five graphs used in the
current experiments are kron21, as-Skitter, cit-Patents, sx-stackoverflow and dbpedia-link (about 20 GB).

Checked against the lab files: kron21, flickr-growth (KONECT), in-2004 (SuiteSparse LAW; the lab built it from the
LAW BVGraph instead) and wiki-Talk (SNAP text) come out byte-identical (`.sg` and `.wsg`). web-Google (SuiteSparse):
`default` and `random` are identical; `hubsort` has the same hub block but places the non-hub vertices differently,
because the lab's copy of the older SNAP graphs was made with an earlier reorderer build. The other graphs were not
rebuilt for the check.

The lab copies are also packed as `<graph>.tar.zst` (all orders) in `adaptive-cache/chtc_pkg/graphs/` on the lab
machine; unpack with `zstd -dc G.tar.zst | tar -xf -`.

`converter` also reads other formats (see `gapbs/converter -h`): e.g. `-f graph.mtx -b out.sg` or `-g 16 -b out.sg`.

## Run

Quick local check with no graph file (synthetic Kronecker 2^16, 4 cores, about 30 s on the lab machine):

```bash
source env.sh
export OMP_NUM_THREADS=4
run-sniper --roi --no-cache-warming -n 4 -c cs_phru8_2m_gdram -d $PWD/out/smoke -- \
    $ACACHE/gapbs/pr_spmv_omp -g 16 -n 1 -i 1
tail out/smoke/cachesim.out
```

A real run:

```bash
source env.sh
export OMP_NUM_THREADS=8          # must equal -n (one application thread per simulated core)
run-sniper --roi --no-cache-warming -n 8 -c cs_phru8_16m_gdram -d $PWD/out/run1 -- \
    $ACACHE/gapbs/pr_spmv_omp_dyn -f /abs/path/graph.sg -n 1 -i 1
```

Always pass `--roi` and `--no-cache-warming`, and use absolute paths after `--`. Results go to
`out/run1/simulation/sim.out` (Sniper) and `out/run1/cachesim.out` (CacheSim). The configs are listed in
`CHTC_SNIPER_CACHESIM_SETUP.md` section 4.2.

### Experiment scripts: `run.sh`, `sweep.sh`, `collect.py`

`run.sh` does one run from `key=value` arguments (the header of `run.sh` lists them all with defaults):

```bash
./run.sh app=pr_spmv_omp_dyn graph=com-Orkut                       # random order, 8 cores, cs_srrip64_16m_gdram
./run.sh app=sssp_omp graph=kron21 order=hubsort cfg=cs_phru8_16m_gdram cores=4
./run.sh app=bfs_omp graph=g16 cs="--num-cache-sets 2048" exp=llc_small    # override CacheSim options
./run.sh app=bc_omp graph=web-Google dry=1                         # print the command only
```

- `graph=` is a directory under `graphs/` (`order=` picks `random` (default), `default` or `hubsort`; sssp gets
  the `.weighted.wsg`), `g<N>`/`u<N>` for a synthetic graph, or a file path.
- `cs="..."` is appended to the cfg's `caching_protocol/cachesim/args`. CacheSim keeps the last value of a repeated
  option, so anything in `cs=` overrides the cfg. `sniper="key=value ..."` adds Sniper `-g` overrides.
- Output: `out/<exp>/<name>/` (`exp=` default `misc`; `name=` defaults to app, graph, order, cfg, cores, plus a
  hash of `cs`/`sniper`/`appargs`). `run.json` there records the arguments, the command, the flex/CacheSim/
  flex_snipersim revisions (`-dirty` if modified), host, wall time and status. A run with status `ok` is skipped
  when asked again (`force=1` reruns it).

`sweep.sh LIST [-j N] [key=value ...]` runs one `run.sh` per line of LIST, N at a time; command-line `key=value`s
are defaults for every line. Rerunning a sweep resumes it.

```bash
cat > pr.list <<'LIST'
app=pr_spmv_omp_dyn graph=com-Orkut cfg=cs_srrip64_16m_gdram
app=pr_spmv_omp_dyn graph=com-Orkut cfg=cs_phru8_16m_gdram
app=pr_spmv_omp_dyn graph=com-Orkut cfg=cs_phru8_16m_gdram cs="--num-cache-ways 8"
LIST
./sweep.sh pr.list -j 3 exp=pr_orkut
./collect.py out/pr_orkut -o pr_orkut.csv
```

`collect.py [DIR ...] [-o CSV]` writes one row per run: arguments, status, revisions, ROI time / instructions /
cycles / IPC (sim.out), LLC hits / misses / MPKI, DRAM reads / writes / average read latency, cache-to-cache reads
and LLC dirty evictions (cachesim.out).

## CHTC

Run these from `chtc/`. Large files live in `/staging/v/vramadas/sniper/`, and graphs in
`/staging/v/vramadas/popt_graphs/<graph>/<graph>.<order>.sg`.

1. **Image:** `condor_submit -i build_image.sub`, then run `./build_image.sh` inside the job. Building in a batch
   job fails in apptainer's fakeroot stage. Then `mv sniper-cachesim.sif /staging/v/vramadas/sniper/`.
2. **Build:** `./make_src_tarball.sh && condor_submit build.sub` runs `../build.sh` in the container. Then
   `mv sniper_cachesim_build.tgz /staging/v/vramadas/sniper/`. The build logs come back in `build_logs.tgz`.
3. **Smoke test:** `condor_submit smoke.sub` (synthetic Kronecker 2^16, 4 cores, a few minutes).
4. **Runs:** edit `runs.txt` (`cfg, app, graph dir, graph file, cores, name`), then `condor_submit sniper.sub`.
   Tune `request_memory` from the first job's `MemoryUsage`.

## License

BSD 3-clause (`LICENSE`). Submodules keep their own licenses: CacheSim BSD 3-clause, ChampSim Apache 2.0,
snipersim MIT (see also its `LICENSE.academic`). `gapbs/` is a modified copy of gapbs (BSD 3-clause,
`gapbs/LICENSE.txt`); `gapbs/src/sim_api.h` is from Sniper (MIT, `gapbs/src/LICENSE.sim_api.txt`). `graphs/reorder/` is from
Graph-Reordering-IISWC18 (MIT, `graphs/reorder/LICENSE`).
