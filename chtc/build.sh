#!/bin/bash
# Runs inside sniper-cachesim.sif: unpack the acache tree, run ./build.sh, package the result.
# Input: acache_src.tgz (from make_src_tarball.sh). Output: sniper_cachesim_build.tgz, build_logs.tgz.
set -euxo pipefail
TOP=$PWD
tar xzf acache_src.tgz
trap 'tar czf $TOP/build_logs.tgz -C $TOP/acache build_logs 2>/dev/null || true' EXIT
cd acache
./build.sh -j "$(nproc)" champsim cachesim sniper gapbs env
cd $TOP
PKG=(acache/env.sh acache/flex_snipersim acache/CacheSim/bin_lib acache/CacheSim/bin acache/CacheSim/configs)
[ -d acache/gapbs_magic ] && PKG+=(acache/gapbs_magic)
tar czf sniper_cachesim_build.tgz --exclude='*.o' --exclude='CMakeFiles' --exclude='.git' "${PKG[@]}"
ls -lh sniper_cachesim_build.tgz
