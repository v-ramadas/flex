# acache: Sniper + CacheSim on CHTC

Job scripts for running Sniper (`flex_snipersim`) with CacheSim as its memory hierarchy on CHTC.
Full background: `CHTC_SNIPER_CACHESIM_SETUP.md`.

## Layout

```
acache/
  CacheSim/         submodule  v-ramadas/CacheSim        multicore             -> CacheSim/bin_lib/libcachesim_embed.so
  flex_snipersim/   submodule  v-ramadas/snipersim       cachesim-integration  -> flex_snipersim/lib/sniper (links the .so above)
  ChampSim/         submodule  v-ramadas/ChampSim        adaptive-block-size   build-only: CacheSim needs ../ChampSim (tracereader + vcpkg libs)
  gapbs_magic/src/  GAP sources with Sniper ROI magic (copy from the lab machine)
  build.sh          builds everything in order and links Sniper to CacheSim
  env.sh            written by build.sh; source before run-sniper
  chtc/             HTCondor image/build/run jobs
```

Clone: `git clone --recurse-submodules <this repo>` (or `git submodule update --init`).
Build (inside the container): `./build.sh` (all steps), or `./build.sh -j 16 cachesim sniper` for some steps.
Steps: `submodules champsim cachesim sniper gapbs env`; logs go to `build_logs/`.
Run: `source env.sh; run-sniper --roi --no-cache-warming -n 8 -c cs_phru8_16m_gdram -d <out> -- <abs path to app> ...`

Staging layout: `/staging/v/vramadas/sniper/{sniper-cachesim.sif, sniper_cachesim_build.tgz}`; graphs come from
`/staging/v/vramadas/popt_graphs/<graph>/<graph>.<order>.sg`.

## Steps (run from `chtc/`)

1. Image: `condor_submit build_image.sub`, then `mv sniper-cachesim.sif /staging/v/vramadas/sniper/`
2. Copy `gapbs_magic/src` from the lab machine into `../gapbs_magic/src` (and optionally
   `flex_snipersim/deps_cache` to skip the SDE/Pin downloads).
3. Build: `./make_src_tarball.sh && condor_submit build.sub` (runs `../build.sh` in the container), then check `build_logs.tgz` and
   `mv sniper_cachesim_build.tgz /staging/v/vramadas/sniper/`
4. Smoke test: `condor_submit smoke.sub`, then `tar xzf smoke.tgz; grep "Time (ns)" out/smoke/simulation/sim.out`
5. Runs: edit `runs.txt` (`cfg, app, graph dir, graph file, cores, name`), then `condor_submit sniper.sub`.
   Tune `request_memory` from the first job's `MemoryUsage`.
