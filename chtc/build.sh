#!/bin/bash
# Runs inside sniper-cachesim.sif: guide sections 3.1-3.5.
# Input: acache_src.tgz (flex_snipersim, CacheSim, ChampSim, optional gapbs_magic, optional deps_cache).
# Output: sniper_cachesim_build.tgz (+ build logs in build_logs.tgz).
set -euxo pipefail
J=${JOBS:-$(nproc)}
TOP=$PWD
tar xzf acache_src.tgz
ROOT=$TOP/acache
mkdir -p $TOP/blogs
finish() { cp -f $ROOT/flex_snipersim/build.log $TOP/blogs/ 2>/dev/null || true; tar czf $TOP/build_logs.tgz -C $TOP blogs; }
trap finish EXIT

# 3.1 ChampSim vcpkg libs (fmt, CLI11, lzma, bz2, zlib)
cd $ROOT/ChampSim
git submodule update --init vcpkg
./vcpkg/bootstrap-vcpkg.sh -disableMetrics
./vcpkg/vcpkg install > $TOP/blogs/vcpkg.log 2>&1
ls vcpkg_installed/x64-linux/lib

# 3.2 CacheSim embed library
cd $ROOT/CacheSim
make -j$J BUILD=release BIN_DIR=bin_lib OBJ_DIR=obj_lib embed > $TOP/blogs/cachesim.log 2>&1
make -j$J release >> $TOP/blogs/cachesim.log 2>&1
ls -l bin_lib/libcachesim_embed.so bin/cachesim_multi

# 3.3 Sniper
cd $ROOT/flex_snipersim
export SNIPER_DEPS_CACHE=$ROOT/flex_snipersim/deps_cache
make -j$J TORCH=OFF RISCV=OFF CMAKE_ARGS="-DCACHESIM_BIN_DIR=$ROOT/CacheSim/bin_lib" > build.log 2>&1
ls -l lib/sniper

# 3.4 gapbs_magic (only if its sources were shipped)
if [ -d $ROOT/gapbs_magic/src ]; then
  cd $ROOT/gapbs_magic
  g++ -std=c++11 -Wall -O3 -fopenmp src/pr_spmv_omp_dyn.cc -o pr_spmv_omp_dyn
  g++ -std=c++11 -Wall -O3 -fopenmp src/pr_spmv_omp.cc     -o pr_spmv_omp
  g++ -std=c++11 -Wall -O3 -fopenmp src/bfs.cc              -o bfs_omp
  g++ -std=c++11 -Wall -O3 -fopenmp src/bc.cc               -o bc_omp
  g++ -std=c++11 -Wall -O3          src/pr_spmv.cc          -o pr_spmv
else
  echo "WARNING: no gapbs_magic/src shipped; workload binaries not built" | tee $TOP/blogs/WARNING
fi

# 3.5 Package (drop object files / CMake scratch; keep deps_cache, build/default/lib, scripts, configs)
cd $TOP
PKG=(acache/flex_snipersim acache/CacheSim/bin_lib acache/CacheSim/bin acache/CacheSim/configs)
[ -d acache/gapbs_magic ] && PKG+=(acache/gapbs_magic)
tar czf sniper_cachesim_build.tgz --exclude='*.o' --exclude='CMakeFiles' --exclude='.git' "${PKG[@]}"
ls -lh sniper_cachesim_build.tgz
