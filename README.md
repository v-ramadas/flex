# acache

Top-level repo for adaptive-cache experiments: the **Sniper** multicore simulator with **CacheSim** as its cache
hierarchy and DRAM model, running GAP graph workloads, built and run on CHTC (HTCondor).

Sniper simulates the cores. Its own caches and DRAM are replaced by CacheSim, which is built as a shared library
(`libcachesim_embed.so`) and loaded through `caching_protocol/type = cachesim`. The workloads are GAP benchmark
binaries with Sniper ROI magic instructions (`gapbs_magic/`), reading `.sg` graph files.

```
run-sniper -> sniper (links libcachesim_embed.so) + SDE/Pin frontend -> gapbs_magic/<app> -f <graph>.sg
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
| `gapbs_magic/src/` | GAP sources with Sniper ROI magic (modified copy of [gapbs](https://github.com/sbeamer/gapbs), BSD 3-clause); binaries are built by `build.sh gapbs` | |
| `build.sh` | builds the submodules in order and links Sniper against CacheSim | |
| `env.sh` | written by `build.sh`; source before `run-sniper` | |
| `chtc/` | Apptainer image definition and HTCondor jobs (image build, build, smoke test, batch runs) | |
| `CHTC_SNIPER_CACHESIM_SETUP.md` | full setup notes: configs, reference wall times, known pitfalls | |

## Build

Build on Ubuntu 22.04 (gcc 11, Python 3.10). On CHTC, build inside the container from `chtc/sniper-cachesim.def`,
not on the access point.

```bash
git clone --recurse-submodules <this repo> acache && cd acache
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
| `gapbs` | `gapbs_magic/*` binaries |
| `env` | `env.sh` |

Logs go to `build_logs/<step>.log`. Building Sniper downloads SDE/Pin/XED unless `SNIPER_DEPS_CACHE` points at an
existing dependency cache, so it needs internet access.

## Run

```bash
source env.sh
export OMP_NUM_THREADS=8
run-sniper --roi --no-cache-warming -n 8 -c cs_phru8_16m_gdram -d $PWD/out/run1 -- \
    $ACACHE/gapbs_magic/pr_spmv_omp_dyn -f /abs/path/graph.sg -n 1 -i 1
```

Always pass `--roi` and `--no-cache-warming`, and use absolute paths after `--`. Results go to
`out/run1/simulation/sim.out` (Sniper) and `out/run1/cachesim.out` (CacheSim). The configs are listed in
`CHTC_SNIPER_CACHESIM_SETUP.md` section 4.2.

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
snipersim MIT (see also its `LICENSE.academic`). `gapbs_magic/` is a modified copy of gapbs (BSD 3-clause,
`gapbs_magic/LICENSE.txt`); `gapbs_magic/src/sim_api.h` is from Sniper (MIT, `gapbs_magic/src/LICENSE.sim_api.txt`).
