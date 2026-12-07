#!/bin/bash
# Runs on a CHTC build node: builds sniper-cachesim.sif from sniper-cachesim.def.
set -euxo pipefail
mkdir -p $PWD/apptmp $PWD/appcache
export HOME=$PWD APPTAINER_TMPDIR=$PWD/apptmp APPTAINER_CACHEDIR=$PWD/appcache TMPDIR=$PWD/apptmp
apptainer build $PWD/sniper-cachesim.sif $PWD/sniper-cachesim.def
rm -rf apptmp appcache
apptainer exec sniper-cachesim.sif bash -c 'gcc --version | head -1; cmake --version | head -1; python3 --version'
