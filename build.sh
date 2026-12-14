#!/bin/bash
# Build CacheSim and Sniper (flex_snipersim) from the submodules and link Sniper against CacheSim.
#
#   ./build.sh [-j N] [step ...]        steps: submodules champsim cachesim sniper gapbs env  (default: all)
#
# Run it inside the sniper-cachesim container (chtc/sniper-cachesim.def), not on the CHTC access point.
# ChampSim is only needed at build time: CacheSim compiles ChampSim's tracereader and links the vcpkg
# libs from ../ChampSim/vcpkg_installed.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
JOBS=$(nproc)
if [ "${1:-}" = "-j" ]; then JOBS=$2; shift 2; fi
STEPS=("$@")
[ ${#STEPS[@]} -eq 0 ] && STEPS=(submodules champsim cachesim sniper gapbs env)

export SNIPER_DEPS_CACHE=${SNIPER_DEPS_CACHE:-$ROOT/flex_snipersim/deps_cache}
# CMake >= 4 rejects projects with cmake_minimum_required < 3.5 (vcpkg's bzip2 port, possibly Sniper deps);
# this lets them configure with the old policies. Ignored by CMake 3.x.
export CMAKE_POLICY_VERSION_MINIMUM=${CMAKE_POLICY_VERSION_MINIMUM:-3.5}
CACHESIM_LIB_DIR=$ROOT/CacheSim/bin_lib
LOGS=$ROOT/build_logs
mkdir -p "$LOGS"

log() { echo "==> $*"; }
run() { local name=$1; shift; log "$name (log: $LOGS/$name.log)"
        if ! "$@" > "$LOGS/$name.log" 2>&1; then echo "FAILED: $name"; tail -n 30 "$LOGS/$name.log"; exit 1; fi; }

step_submodules() {
  cd "$ROOT"
  log "submodules"
  # --remote: check out the tip of each submodule's branch in .gitmodules (CacheSim multicore,
  # flex_snipersim cachesim-integration, ChampSim adaptive-block-size), not the commit recorded in flex.
  git submodule update --init --remote CacheSim flex_snipersim ChampSim
  git submodule status
  git -C ChampSim submodule update --init vcpkg
}

step_champsim() {
  cd "$ROOT/ChampSim"
  if ls vcpkg_installed/x64-linux/lib/libfmt.a >/dev/null 2>&1; then log "champsim: vcpkg libs already installed"; return; fi
  [ -x vcpkg/vcpkg ] || run champsim_bootstrap ./vcpkg/bootstrap-vcpkg.sh -disableMetrics
  run champsim_vcpkg ./vcpkg/vcpkg install
  ls vcpkg_installed/x64-linux/lib
}

step_cachesim() {
  cd "$ROOT/CacheSim"
  run cachesim_embed make -j"$JOBS" BUILD=release BIN_DIR=bin_lib OBJ_DIR=obj_lib embed
  run cachesim_multi make -j"$JOBS" release
  ls -l "$CACHESIM_LIB_DIR/libcachesim_embed.so" bin/cachesim_multi
}

step_sniper() {
  cd "$ROOT/flex_snipersim"
  [ -f "$CACHESIM_LIB_DIR/libcachesim_embed.so" ] || { echo "build cachesim first"; exit 1; }
  run sniper make -j"$JOBS" TORCH=OFF RISCV=OFF \
      CMAKE_ARGS="-DCACHESIM_DIR=$ROOT/CacheSim -DCACHESIM_BIN_DIR=$CACHESIM_LIB_DIR"
  local bin; bin=$(readlink -f lib/sniper)
  log "sniper: $bin"
  # The link check: the sniper binary must resolve libcachesim_embed.so to this tree's copy.
  LD_LIBRARY_PATH=$CACHESIM_LIB_DIR ldd "$bin" | grep cachesim_embed
}

step_gapbs() {
  if [ ! -d "$ROOT/gapbs/src" ]; then log "gapbs: no gapbs/src (missing from the checkout); skipping"; return; fi
  cd "$ROOT/gapbs"
  local f="-std=c++11 -Wall -O3"
  log "gapbs"
  g++ $f -fopenmp src/pr_spmv_omp_dyn.cc -o pr_spmv_omp_dyn
  g++ $f -fopenmp src/pr_spmv_omp.cc     -o pr_spmv_omp
  # P-OPT annotated variant (HPCA'21 epoch loop + CacheSim P-OPT hooks): run every policy on it when comparing with popt
  g++ $f -fopenmp -DPOPT_HOOKS -I"$ROOT/CacheSim/inc" src/pr_spmv_omp.cc -o pr_spmv_omp_popt
  g++ $f -fopenmp src/bfs.cc             -o bfs_omp
  g++ $f -fopenmp src/bc.cc              -o bc_omp
  g++ $f -fopenmp src/cc.cc              -o cc_omp
  g++ $f -fopenmp src/cc_sv.cc           -o cc_sv_omp
  g++ $f -fopenmp src/sssp.cc            -o sssp_omp
  g++ $f -fopenmp src/pr.cc              -o pr_omp
  g++ $f          src/pr_spmv.cc         -o pr_spmv
  # graph preparation tools (graphs/prepare_graph.sh): gapbs converter + IISWC18 reorderers, serial builds so the
  # generated/reordered graphs are reproducible
  g++ $f          src/converter.cc       -o converter
  for r in Randomizer HubSort; do
    (cd "$ROOT/graphs/reorder/$r" && g++ -std=c++11 -O3 -Wall graph-reorderer.cc -o graph-reorderer)
  done
}

# env.sh: source it before run-sniper. Paths are relative to env.sh, so the tree can be moved/untarred anywhere.
step_env() {
  cat > "$ROOT/env.sh" <<'EOF'
# source this before running flex_snipersim/run-sniper
ACACHE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export ACACHE
export SNIPER_DEPS_CACHE=${SNIPER_DEPS_CACHE:-$ACACHE/flex_snipersim/deps_cache}
export CACHESIM_DIR=$ACACHE/CacheSim
export SNIPER_SIM_LD_LIBRARY_PATH=$ACACHE/CacheSim/bin_lib
export PATH=$ACACHE/flex_snipersim:$PATH
EOF
  log "env: wrote $ROOT/env.sh"
}

for s in "${STEPS[@]}"; do "step_$s"; done
log "done"
