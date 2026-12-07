#!/bin/bash
# Build the GAP graph inputs used by the experiments, in the lab's layout:
#   <OUT>/<G>/<G>.default.sg            source vertex ids kept (gaps included), gapbs converter (-s if undirected)
#   <OUT>/<G>/<G>.random.sg             IISWC18 Randomizer -l 0        (random vertex order)
#   <OUT>/<G>/<G>.hubsort.sg            IISWC18 HubSort -l 0           (out-degree > average = hubs, sorted to the lowest ids)
#   <OUT>/<G>/<G>.<order>.weighted.wsg  make_wsg.py --weight 1         (sssp inputs; skip with NO_WSG=1)
#   <OUT>/<G>/<G>.*.log                 converter / reorderer output ("Graph has N nodes and M edges")
#
#   prepare_graph.sh <G> <source> <directed|undirected> [OUT]          (OUT defaults to graphs/)
#
# <source>:
#   gen:<args>        GAP synthetic graph, e.g. gen:"-g 21" (Kronecker 2^21, avg degree 16), gen:"-u 25" (uniform
#                     random). Always undirected.
#   <file or URL>     edge list: .el, SNAP/KONECT text ("u v ..." per line, '#'/'%' comment lines skipped), or
#                     MatrixMarket .mtx (read by the converter: 1-based ids -> 0-based, symmetric = both directions).
#                     Optionally .gz/.bz2-compressed. URLs are downloaded
#                     into <OUT>/<G>/src/ first. Only the first two columns are used.
#
# The tools come from build.sh (step `gapbs`): gapbs_magic/converter, graphs/reorder/{Randomizer,HubSort}/graph-reorderer.
# Everything runs single-threaded (OMP_NUM_THREADS=1, serial reorderer builds) so outputs are reproducible.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
G=${1:?usage: prepare_graph.sh <G> <source> <directed|undirected> [OUT]}
SRC=${2:?missing <source>}
KIND=${3:?missing directed|undirected}
OUT=${4:-$HERE}
CONV=$ROOT/gapbs_magic/converter
RE=$HERE/reorder
for t in "$CONV" "$RE/Randomizer/graph-reorderer" "$RE/HubSort/graph-reorderer"; do
  [ -x "$t" ] || { echo "missing $t: run ./build.sh gapbs"; exit 1; }
done
case $KIND in directed) S="" ;; undirected) S="-s" ;; *) echo "kind must be directed or undirected"; exit 1 ;; esac
export OMP_NUM_THREADS=1
D=$OUT/$G; mkdir -p "$D"
log() { echo "[$(date +%T)] $G: $*"; }

if [[ $SRC == gen:* ]]; then
  log "default.sg (generated ${SRC#gen:})"
  # shellcheck disable=SC2086
  "$CONV" ${SRC#gen:} -b "$D/$G.default.sg" > "$D/$G.default.convert.log" 2>&1
else
  if [[ $SRC == http://* || $SRC == https://* ]]; then
    mkdir -p "$D/src"; f=$D/src/$(basename "${SRC%%\?*}")
    [ -s "$f" ] || { log "download $SRC"; curl -sfL -o "$f.part" "$SRC" && mv "$f.part" "$f"; }
    SRC=$f
  fi
  [ -s "$SRC" ] || { echo "no such file: $SRC"; exit 1; }
  case $SRC in *.gz) CAT="zcat" ;; *.bz2) CAT="bzcat" ;; *) CAT="cat" ;; esac
  base=${SRC%.gz}; base=${base%.bz2}
  if [[ $base == *.mtx ]]; then
    # MatrixMarket: the converter reads it directly (1-based -> 0-based, symmetric -> both directions), as the lab's
    # SuiteSparse graphs were built
    tmp=$D/$G.input.mtx
    if [ "$CAT" = cat ]; then ln -sf "$(readlink -f "$SRC")" "$tmp"; else $CAT "$SRC" > "$tmp"; fi
  else
    log "edge list from $SRC"
    tmp=$D/$G.input.el
    $CAT "$SRC" | awk '/^[ \t]*[#%]/ {next} NF>=2 {print $1, $2}' > "$tmp"
  fi
  log "default.sg"
  "$CONV" -f "$tmp" $S -b "$D/$G.default.sg" > "$D/$G.default.convert.log" 2>&1
  rm -f "$tmp"
fi
grep -h 'Graph has' "$D/$G.default.convert.log" | tail -1

log "random.sg / hubsort.sg"
"$RE/Randomizer/graph-reorderer" -f "$D/$G.default.sg" -l 0 -b "$D/$G.random.sg"  > "$D/$G.random.reorder.log" 2>&1
"$RE/HubSort/graph-reorderer"    -f "$D/$G.default.sg" -l 0 -b "$D/$G.hubsort.sg" > "$D/$G.hubsort.reorder.log" 2>&1

if [ "${NO_WSG:-0}" != 1 ]; then
  log "weighted .wsg"
  for o in default random hubsort; do
    python3 -I "$HERE/make_wsg.py" "$D/$G.$o.sg" "$D/$G.$o.weighted.wsg" --weight 1 > /dev/null
  done
fi
log "done: $(ls "$D" | grep -c 'sg$') graph files in $D"
