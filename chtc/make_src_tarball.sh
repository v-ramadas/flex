#!/bin/bash
# Pack the acache tree (with submodules, their .git for ChampSim's vcpkg submodule) for build.sub.
set -euo pipefail
cd "$(dirname "$0")/.."
git submodule update --init --remote CacheSim flex_snipersim ChampSim   # branch tips, see build.sh
git submodule status
[ -d gapbs_magic/src ] || echo "note: gapbs_magic/src missing (missing from the checkout)"
cd ..
tar czf acache/chtc/acache_src.tgz --exclude='acache/chtc/*.tgz' --exclude='acache/chtc/*.sif' \
    --exclude='acache/chtc/logs' --exclude='acache/build_logs' acache
ls -lh acache/chtc/acache_src.tgz
