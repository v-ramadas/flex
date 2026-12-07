# acache: Sniper + CacheSim on CHTC

Job scripts for running Sniper (`flex_snipersim`) with CacheSim as its memory hierarchy on CHTC.
Full background: `CHTC_SNIPER_CACHESIM_SETUP.md`.

The source repos are cloned side by side here (gitignored), at the pinned commits:

| Dir | Repo / branch | Commit |
|---|---|---|
| `flex_snipersim/` | v-ramadas/snipersim `cachesim-integration` | 517ddf1 |
| `CacheSim/` | v-ramadas/CacheSim `multicore` | 071a9d0 |
| `ChampSim/` | v-ramadas/ChampSim `adaptive-block-size` | 5cb7fea |
| `gapbs_magic/` | not in git. Copy `src/` from the lab machine | - |

Staging layout: `/staging/v/vramadas/sniper/{sniper-cachesim.sif, sniper_cachesim_build.tgz}`; graphs come from
`/staging/v/vramadas/popt_graphs/<graph>/<graph>.<order>.sg`.

## Steps (run from `chtc/`)

1. Image: `condor_submit build_image.sub`, then `mv sniper-cachesim.sif /staging/v/vramadas/sniper/`
2. Copy `gapbs_magic/src` from the lab machine into `../gapbs_magic/src` (and optionally
   `flex_snipersim/deps_cache` to skip the SDE/Pin downloads).
3. Build: `./make_src_tarball.sh && condor_submit build.sub`, then check `build_logs.tgz` and
   `mv sniper_cachesim_build.tgz /staging/v/vramadas/sniper/`
4. Smoke test: `condor_submit smoke.sub`, then `tar xzf smoke.tgz; grep "Time (ns)" out/smoke/simulation/sim.out`
5. Runs: edit `runs.txt` (`cfg, app, graph dir, graph file, cores, name`), then `condor_submit sniper.sub`.
   Tune `request_memory` from the first job's `MemoryUsage`.
