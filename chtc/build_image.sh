#!/bin/bash
# Runs on a CHTC build node: builds sniper-cachesim.sif from sniper-cachesim.def.
set -euxo pipefail
apptainer build sniper-cachesim.sif sniper-cachesim.def
apptainer exec sniper-cachesim.sif bash -c 'gcc --version | head -1; cmake --version | head -1; python3 --version'
