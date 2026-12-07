#!/bin/bash
# Pack the pinned source trees (and gapbs_magic / deps_cache if present) for build.sub.
set -euo pipefail
cd "$(dirname "$0")/../.."          # parent of acache/
ITEMS=(acache/flex_snipersim acache/CacheSim acache/ChampSim)
[ -d acache/gapbs_magic/src ] && ITEMS+=(acache/gapbs_magic) || echo "note: acache/gapbs_magic/src missing (copy it from the lab machine)"
tar czf acache/chtc/acache_src.tgz "${ITEMS[@]}"
ls -lh acache/chtc/acache_src.tgz
