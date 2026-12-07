# Running Sniper + CacheSim on CHTC (HTCondor): setup guide for an agent

Written 2026-12-07 from the working setup on the lab machine (`/nobackup.1/vishnu/adaptive-cache`, Ubuntu 22.04,
gcc 11.4, CMake 4.x, Python 3.10). Everything below was verified there; items marked **[verify on CHTC]** were not.

## 0. What is being run

Sniper 9.0 (fork) simulates the cores; its cache hierarchy and DRAM are replaced by CacheSim, loaded as a shared
library (`libcachesim_embed.so`) through `caching_protocol/type = cachesim`. Workloads are GAP benchmark binaries
with Sniper ROI magic instructions (`gapbs_magic/`), reading `.sg` graph files.

```
run-sniper (Python) -> sniper (C++, links libcachesim_embed.so) + SDE/Pin frontend -> gapbs_magic/<app> -f <graph>.sg
                                     \-> CacheSim configs (CACHESIM_DIR/configs/*.yaml)
```

## 1. Repositories (clone side by side in one directory)

The Sniper build expects CacheSim at `../CacheSim` and CacheSim expects ChampSim at `../ChampSim`.

| Directory | Repo | Branch | Commit used | Why |
|---|---|---|---|---|
| `flex_snipersim/` | https://github.com/v-ramadas/snipersim (public fork of snipersim/snipersim 9.0) | `cachesim-integration` | `517ddf1` | Sniper + the `cachesim` memory manager, MSHR model, `cs_*.cfg` configs, patched dep fetcher |
| `CacheSim/` | https://github.com/v-ramadas/CacheSim | `multicore` | `071a9d0` | The cache/DRAM simulator, built as `libcachesim_embed.so` |
| `ChampSim/` | https://github.com/v-ramadas/ChampSim | `adaptive-block-size` | `5cb7fea` | Only for CacheSim's build: `src/tracereader.cc`, `inc/`, and the vcpkg-installed libs (fmt, CLI11, lzma, bz2, zlib) |

All three repos clone anonymously over HTTPS (checked 2026-12-07 with `git ls-remote`), so no credentials are
needed. Check out the listed commits explicitly: the branches may move on.

```bash
mkdir -p ~/acache && cd ~/acache
git clone -b cachesim-integration https://github.com/v-ramadas/snipersim.git flex_snipersim
git clone -b multicore            https://github.com/v-ramadas/CacheSim.git CacheSim
git clone -b adaptive-block-size  https://github.com/v-ramadas/ChampSim.git ChampSim
(cd flex_snipersim && git checkout 517ddf1) ; (cd CacheSim && git checkout 071a9d0) ; (cd ChampSim && git checkout 5cb7fea)
```

### Not in any git repo: must be copied from the lab machine

| Item | Lab path | Size | Notes |
|---|---|---|---|
| GAP sources with ROI magic | `adaptive-cache/gapbs_magic/` (`src/`, `README.md`) | small | Not version controlled. Copy `src/` and rebuild (section 3.4). Includes the `reader.h` fix that avoids a Sniper pre-ROI deadlock on large directed graphs. **Consider pushing it to a repo first (user's call).** |
| Graph inputs (`.sg`) | `adaptive-cache/gapbs_traces/inputs/<graph>/<graph>.<order>.sg` | kron21 0.27 GB; dbpedia-link 1.38 GB per order | Orders: `default`, `random`, `hubsort`. Too big for the CHTC home transfer: use `/staging` (section 5). |
| Sniper dependency cache (optional) | `adaptive-cache/flex_snipersim/deps_cache/` | 332 MB | SDE 10.13.1, Pin, XED, mbuild, pinplay-tools, McPAT. Copying it avoids re-downloading (the SDE download is from Intel). Otherwise `make` fetches it (needs outbound internet). |

## 2. Build environment (container)

Use an Ubuntu 22.04 container: everything was verified on 22.04 / gcc 11.4 / Python 3.10. CHTC runs jobs in
Apptainer or Docker containers [verify current CHTC container docs]. Package list = `flex_snipersim/docker/Dockerfile-ubuntu-22.04`
(core part) + what CacheSim and vcpkg need:

```dockerfile
FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive TZ=UTC
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential cmake ninja-build ccache git ca-certificates curl wget zip unzip tar bzip2 xz-utils pkg-config \
    python3 python3-dev python3-venv python3-setuptools python3-wheel python3-numpy python3-yaml \
    libboost-dev libsqlite3-dev zlib1g-dev libbz2-dev liblzma-dev \
    libglib2.0-dev libpixman-1-dev libfdt-dev \
 && rm -rf /var/lib/apt/lists/*
```

- Ubuntu 22.04's apt CMake is 3.22. It built Sniper's deps here with CMake 4.x; if Sniper's `CMakeLists.txt` asks
  for a newer minimum, install CMake from Kitware's tarball or `pip install cmake` [verify].
- No RISC-V toolchain (clang-15/lld-15) and no PyTorch needed: build with `RISCV=OFF TORCH=OFF`.
- Build the image once, push it to a registry (`docker://...`) or convert to `.sif` (`apptainer build`), and use it
  both for the build job and the run jobs, so the binaries match the runtime libraries.

## 3. Build (inside the container; do it once, then tar the result)

Paths below assume the three repos in `$ROOT` (e.g. `$ROOT=$PWD` in the job's scratch dir).

### 3.1 ChampSim's vcpkg libraries (needed by CacheSim's Makefile)

CacheSim links `-lfmt -lCLI11 -llzma -lbz2 -lz` from `ChampSim/vcpkg_installed/x64-linux/{include,lib}`.

```bash
cd $ROOT/ChampSim
git submodule update --init vcpkg          # pinned vcpkg 2022.02.02 (1de2026f)
./vcpkg/bootstrap-vcpkg.sh -disableMetrics
./vcpkg/vcpkg install                       # manifest mode: vcpkg.json -> vcpkg_installed/x64-linux/
ls vcpkg_installed/x64-linux/lib            # expect libfmt.a libCLI11.a liblzma.a libbz2.a libz.a
```

(Needs outbound internet. Alternative: copy `ChampSim/vcpkg_installed/` from the lab machine, ~tens of MB.)

### 3.2 CacheSim library for Sniper

```bash
cd $ROOT/CacheSim
make -j$(nproc) BUILD=release BIN_DIR=bin_lib OBJ_DIR=obj_lib embed     # -> bin_lib/libcachesim_embed.so
make -j$(nproc) release                                                  # optional: bin/cachesim_multi (standalone replays, goldens)
```

Optional sanity check (needs the Pin traces, which are not shipped, so usually skip on CHTC):
`python3 tests/regression/run_regression.py baseline` must print 24 PASS.

### 3.3 Sniper (fork)

```bash
cd $ROOT/flex_snipersim
export SNIPER_DEPS_CACHE=$ROOT/flex_snipersim/deps_cache   # copy the lab cache here to skip the downloads
make -j$(nproc) TORCH=OFF RISCV=OFF CMAKE_ARGS="-DCACHESIM_BIN_DIR=$ROOT/CacheSim/bin_lib" > build.log 2>&1
ls -l lib/sniper            # symlink -> build/default/lib/sniper
```

- `make` = fetch deps (SDE 10.13.1, pinplay-tools, XED, mbuild, xed-kit, McPAT) -> CMake configure -> build.
- `CACHESIM_DIR` defaults to `../CacheSim`; `CACHESIM_BIN_DIR` is where the build looks for
  `libcachesim_embed.so` and is baked into the binary's RUNPATH. On CHTC the scratch path changes per job, so at
  run time point the loader at the library explicitly with `SNIPER_SIM_LD_LIBRARY_PATH` (section 4).
- The fork's `deps/sniper-deps` already has the Python 3.10 tar-extraction fix (SDE's relative symlinks).
- Build failures: read `build.log`; typical causes are a missing `-dev` package or no internet for the dep fetch.

### 3.4 Workload binaries (`gapbs_magic`)

```bash
cd $ROOT/gapbs_magic          # copied from the lab machine (src/)
g++ -std=c++11 -Wall -O3 -fopenmp src/pr_spmv_omp_dyn.cc -o pr_spmv_omp_dyn   # PageRank pull, schedule(dynamic,16384) - used for dbpedia
g++ -std=c++11 -Wall -O3 -fopenmp src/pr_spmv_omp.cc     -o pr_spmv_omp
g++ -std=c++11 -Wall -O3 -fopenmp src/bfs.cc              -o bfs_omp
g++ -std=c++11 -Wall -O3 -fopenmp src/bc.cc               -o bc_omp
g++ -std=c++11 -Wall -O3          src/pr_spmv.cc          -o pr_spmv
```

`src/sim_api.h` is the Sniper ROI-magic header (copy of `flex_snipersim/include/sim_api.h`).

### 3.5 Package the build

```bash
cd $ROOT/..
tar czf sniper_cachesim_build.tgz acache/flex_snipersim acache/CacheSim/bin_lib acache/CacheSim/configs acache/gapbs_magic
# (exclude flex_snipersim/build/*/ intermediate objects if size matters: keep build/default/lib, lib/, deps_cache/, run-sniper, config/, tools/, scripts/, sift/, include/)
```

Put the tarball in `/staging/<netid>/` [verify CHTC staging rules and quota].

## 4. Running

### 4.1 Environment (every run)

```bash
export SNIPER_DEPS_CACHE=$ROOT/flex_snipersim/deps_cache   # run-sniper finds SDE/Pin through it
export CACHESIM_DIR=$ROOT/CacheSim                         # configs say ${CACHESIM_DIR}/configs/...
export SNIPER_SIM_LD_LIBRARY_PATH=$ROOT/CacheSim/bin_lib   # where libcachesim_embed.so is (run-sniper overrides LD_LIBRARY_PATH)
export OMP_NUM_THREADS=8                                   # = -n (simulated cores)
```

### 4.2 Command

```bash
$ROOT/flex_snipersim/run-sniper --roi --no-cache-warming -n 8 -c cs_phru8_16m_gdram -d $OUT/<run_name> -- \
    $ROOT/gapbs_magic/pr_spmv_omp_dyn -f $GRAPHS/dbpedia-link/dbpedia-link.default.sg -n 1 -i 1
```

- **Always** `--roi` (ROI from the magic instructions) and `--no-cache-warming` (CacheSim only sees accesses
  while models are enabled). Use **absolute paths** after `--`.
- Configs (in `flex_snipersim/config/`, all `#include gainestown` + CacheSim args):

| Config | LLC | Policy / block | DRAM |
|---|---|---|---|
| `cs_srrip64_16m_gdram` / `cs_srrip64_2m_gdram` | 16 MB / 2 MB, 16-way | SRRIP, 64B (baseline) | gainestown: 45 ns, 7.6 GB/s per controller, 1 controller per 4 cores, queue on |
| `cs_phru8_16m_gdram` / `cs_phru8_2m_gdram` | same | PHRU, 8B | same |
| `cs_phru8_16m_gdram_lwb` / `cs_phru8_2m_gdram_lwb` | same | PHRU 8B + `--llc-line-writeback` | same |
| `cs_*_16m.cfg` without `_gdram` | | | fast_nehalem-like flat DRAM (no bandwidth limit) - not for results |

- Any CacheSim option can be appended per run: `-g '--caching_protocol/cachesim/args=... full args string ...'`
  (the whole args string is replaced, so copy it from the cfg and add flags). Easier: add a new `.cfg`.
- MSHR model options (defaults on): `caching_protocol/cachesim/{mshr, mshr_model, mshr_inflight_hits, mshr_wait_before_start}`.
- **Do not use policy `hru`** inside Sniper (it needs offline hub labels; behaves as LRU). Use `phru`.
- Policies that need trace files (`belady`, `grasp`, `popt`, `hub_oracle`, `--l1-amoeba`) are refused in Sniper.

### 4.3 Outputs

`$OUT/<run>/simulation/{sim.out, sim.stats, sim.stats.sqlite3, sim.cfg}` (Sniper) and `$OUT/<run>/cachesim.out`
(CacheSim's own stats: LLC misses, DRAM reads/writes and queue delays, writeback full/partial counts).
ROI time: `grep "Time (ns)" simulation/sim.out`. MSHR stats are in `sim.stats.sqlite3` (object `L1-D-mshr`).

### 4.4 Smoke test (run this first, minutes)

```bash
$ROOT/flex_snipersim/run-sniper --roi --no-cache-warming -n 4 -c cachesim_fastnh -d $OUT/smoke -- \
    $ROOT/gapbs_magic/pr_spmv_omp -g 16 -n 1 -i 1          # synthetic Kronecker 2^16, no input file needed
grep "Time (ns)" $OUT/smoke/simulation/sim.out && head $OUT/smoke/cachesim.out
```

Expect a few minutes of wall time. If it dies immediately, check Pin/SDE (section 6).

### 4.5 Reference wall times / resources (lab machine, 8 simulated cores, dbpedia-link, 1 PR iteration)

| Run | ROI simulated time | Wall time |
|---|---|---|
| SRRIP64 16 MB default order | 194 ms | 23 min |
| PHRU8 16 MB default | 167 ms | 34 min |
| SRRIP64 / PHRU8 2 MB default | 369 / 352 ms | 57 / 69 min |
| random order, 16 MB / 2 MB | 288-437 / 537-625 ms | 74-79 / 114-120 min |

Sniper runs one host thread per simulated core plus helpers: request **`request_cpus = 8`** for `-n 8`.
Peak memory was not measured: start with **`request_memory = 32GB`** for dbpedia-link (1.4 GB graph, kron21 is
much smaller), read `MemoryUsage` in the job log, then lower it. Disk: build (~2-3 GB unpacked incl. deps) + graph +
outputs (MBs).

## 5. CHTC job layout (HTCondor) [verify against current CHTC guides]

### 5.1 Data placement

- `/staging/<netid>/sniper_cachesim_build.tgz` (build tarball, section 3.5), `/staging/<netid>/graphs/<graph>.<order>.sg`.
- In the submit file, large `/staging` inputs are transferred with `osdf:///chtc/staging/<netid>/...` URLs (CHTC's
  current recommendation for files > ~1 GB) or read in place, depending on the CHTC pool rules; small files
  (scripts, configs) come from the submit node home dir.
- Job needs `requirements = (HasCHTCStaging == true)` if it reads `/staging` directly.

### 5.2 Wrapper `run_sniper_job.sh`

```bash
#!/bin/bash
# args: <config> <app> <graph file name> <cores> <run name>
set -euo pipefail
CFG=$1; APP=$2; GRAPH=$3; N=$4; NAME=$5
ROOT=$PWD/acache
tar xzf sniper_cachesim_build.tgz                       # -> acache/...
export SNIPER_DEPS_CACHE=$ROOT/flex_snipersim/deps_cache CACHESIM_DIR=$ROOT/CacheSim \
       SNIPER_SIM_LD_LIBRARY_PATH=$ROOT/CacheSim/bin_lib OMP_NUM_THREADS=$N
$ROOT/flex_snipersim/run-sniper --roi --no-cache-warming -n $N -c $CFG -d $PWD/out/$NAME -- \
    $ROOT/gapbs_magic/$APP -f $PWD/$GRAPH -n 1 -i 1 > $NAME.runlog 2>&1 || true
tar czf $NAME.tgz out/$NAME $NAME.runlog              # returned to the submit node
```

### 5.3 Submit file `sniper.sub`

```
universe                = container
container_image         = docker://<registry>/<user>/sniper-cachesim:ubuntu22.04   # or file:///staging/<netid>/sniper.sif
executable              = run_sniper_job.sh
arguments               = $(cfg) $(app) $(graph) 8 $(name)
transfer_input_files    = osdf:///chtc/staging/<netid>/sniper_cachesim_build.tgz, osdf:///chtc/staging/<netid>/graphs/$(graph)
should_transfer_files   = YES
when_to_transfer_output = ON_EXIT
transfer_output_files   = $(name).tgz
log    = logs/$(name).log
output = logs/$(name).out
error  = logs/$(name).err
request_cpus   = 8
request_memory = 32GB
request_disk   = 20GB
queue cfg, app, graph, name from runs.txt
```

`runs.txt`, one run per line:
```
cs_srrip64_16m_gdram, pr_spmv_omp_dyn, dbpedia-link.default.sg, def_srrip64_16m
cs_phru8_16m_gdram,   pr_spmv_omp_dyn, dbpedia-link.default.sg, def_phru8_16m
```

### 5.4 Build job

Building needs internet (vcpkg, Sniper deps) unless the lab caches are shipped. Do it once in an interactive job
in the same container (`condor_submit -i build.sub` with `request_cpus = 16`), run sections 3.1-3.5, copy the
tarball to `/staging`.

## 6. Known pitfalls

1. **Pin/SDE in a container** [verify on CHTC]: Pin launches the app as a traced child. If the container's seccomp
   profile or `kernel.yama.ptrace_scope` blocks it, run-sniper fails at startup (no ROI reached). The smoke test
   (4.4) catches this. On the lab machine gdb-attach is blocked but Pin works (parent-child tracing is allowed with
   ptrace_scope=1).
2. **Deadlock before ROI on large directed graphs** ("No threads running... Application has deadlocked"): use the
   `gapbs_magic` binaries (their `reader.h` reads the whole graph before the first OpenMP region), not stock gapbs.
3. **Library mismatch**: the sniper binary must run with the `libcachesim_embed.so` it was built against; always set
   `SNIPER_SIM_LD_LIBRARY_PATH`. Rebuild both after changing CacheSim headers.
4. **Determinism**: 8-thread Sniper runs vary by ~1% run to run; repeat runs for error bars.
5. **Snoop filter is unbounded** in CacheSim's coherence model (not yet sized) - note it in results.
6. **OpenMP schedule**: `pr_spmv_omp` (static) puts all hubs of a low-id ordering on thread 0 for dbpedia default;
   use `pr_spmv_omp_dyn` for balanced cores.
7. Sniper's `--cache-only`/`nehalem-lite` modes are not memory-only swaps; use the `cs_*` configs (gainestown core).

## 7. Checklist for the agent

1. [ ] Container image built (section 2) and accessible from CHTC.
2. [ ] Repos cloned at the listed commits; `gapbs_magic/src`, graphs and (optionally) `deps_cache` copied from the lab machine.
3. [ ] ChampSim vcpkg libs installed; `CacheSim/bin_lib/libcachesim_embed.so` built.
4. [ ] Sniper built with `CMAKE_ARGS=-DCACHESIM_BIN_DIR=...`; `flex_snipersim/lib/sniper` exists.
5. [ ] gapbs_magic binaries built.
6. [ ] Smoke test passes in an interactive CHTC job (prints ROI time; `cachesim.out` present).
7. [ ] One dbpedia-link run reproduces the lab number within ~1% (e.g. `cs_phru8_16m_gdram`, default order:
       ROI ~167 ms; `cs_srrip64_16m_gdram`: ~194 ms).
8. [ ] Batch submitted with `runs.txt`; memory request tuned from the first job's log.
