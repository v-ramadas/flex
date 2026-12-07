#!/bin/bash
# args: <config> <app> <graph .sg file name, or -g<scale> for synthetic Kronecker> <cores> <run name>
set -uo pipefail
CFG=$1; APP=$2; GRAPH=$3; N=$4; NAME=$5
TOP=$PWD
ROOT=$TOP/acache
tar xzf sniper_cachesim_build.tgz
export SNIPER_DEPS_CACHE=$ROOT/flex_snipersim/deps_cache CACHESIM_DIR=$ROOT/CacheSim \
       SNIPER_SIM_LD_LIBRARY_PATH=$ROOT/CacheSim/bin_lib OMP_NUM_THREADS=$N
case "$GRAPH" in
  -g*) INPUT=(-g "${GRAPH#-g}") ;;
  *)   INPUT=(-f "$TOP/$GRAPH") ;;
esac
$ROOT/flex_snipersim/run-sniper --roi --no-cache-warming -n $N -c $CFG -d $TOP/out/$NAME -- \
    $ROOT/gapbs_magic/$APP "${INPUT[@]}" -n 1 -i 1 > $NAME.runlog 2>&1
RC=$?
grep -h "Time (ns)" out/$NAME/simulation/sim.out 2>/dev/null || true
tar czf $NAME.tgz out/$NAME $NAME.runlog
exit $RC
