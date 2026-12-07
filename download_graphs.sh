#!/bin/bash
# Download and build every graph in the list below that is missing from the graph directory (default: graphs/).
# A graph counts as present when <DIR>/<G>/<G>.{default,random,hubsort}.sg exist (and the .weighted.wsg files,
# unless NO_WSG=1). Missing graphs are downloaded into <DIR>/<G>/src/ and built with graphs/prepare_graph.sh; the
# raw download is deleted after a successful build (KEEP_SRC=1 keeps it). A failed graph is reported and skipped.
#
#   ./download_graphs.sh [-d DIR] [-j N] [--max-gb N] [-n] [-l] [graph ...]
#     -d DIR       graph directory (default: graphs/ next to this script)
#     -j N         build up to N graphs at once (default 1). With N > 1 each graph's output goes to
#                  <DIR>/<G>/download.log and the terminal shows only start / OK / FAILED lines. Each build is
#                  single-threaded but the large graphs need tens of GB of RAM each: size N to the machine.
#     --max-gb N   skip graphs whose built files exceed N GB (sizes in the list: 3 orders .sg + .wsg)
#     -n           dry run: print what would be built
#     -l           list the graphs with their source and status, then exit
#     graph ...    only these graphs (default: all in the list)
#
# Needs: ./build.sh gapbs (converter + reorderers), curl, python3-numpy; unzip for ogbn-products; g++ for the
# urand50M / friendster helper tools (built on first use into graphs/tools/). All builds run single-threaded.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
DIR=$ROOT/graphs MAXGB=0 DRY=0 LIST=0 JOBS=1 ONLY=()
while [ $# -gt 0 ]; do
  case $1 in
    -d) DIR=$(mkdir -p "$2" && cd "$2" && pwd); shift 2 ;;
    -j) JOBS=$2; shift 2 ;;
    -j[0-9]*) JOBS=${1#-j}; shift ;;
    --max-gb) MAXGB=$2; shift 2 ;;
    -n) DRY=1; shift ;;
    -l) LIST=1; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) ONLY+=("$1"); shift ;;
  esac
done
PREP=$ROOT/graphs/prepare_graph.sh TOOLS=$ROOT/graphs/tools
SS=https://sparse.tamu.edu/MM
SNAP=https://snap.stanford.edu/data
WDC=http://data.dws.informatik.uni-mannheim.de/hyperlinkgraph/2012-08

# name  kind  GB  method  argument
# twitter-rv = GAP's Twitter graph (Kwak et al. WWW'10 twitter_rv.net, original ids): SuiteSparse GAP/GAP-twitter, a
# weighted .mtx whose weights the converter ignores (the original KAIST link is gone).
#   gen <converter args> | url <edge list or .mtx URL> | ss <SuiteSparse group/name> | konect <name>
#   | ogb <zip URL> | uniform "<n> <m>" | compact <URL> (ids compacted, order kept)
GRAPHS=$(cat <<'EOF'
as-Skitter        undirected   1 ss      SNAP/as-Skitter
cit-Patents       directed     2 ss      SNAP/cit-Patents
com-LiveJournal   undirected   3 ss      SNAP/com-LiveJournal
com-Orkut         undirected   9 url     SNAP_URL/bigdata/communities/com-orkut.ungraph.txt.gz
com-Youtube       undirected   1 ss      SNAP/com-Youtube
dbpedia-link      directed    12 konect  dbpedia-link
flickr-growth     directed     3 konect  flickr-growth
friendster        undirected 133 compact SNAP_URL/bigdata/communities/com-friendster.ungraph.txt.gz
higgs-twitter     directed     1 url     SNAP_URL/higgs-social_network.edgelist.gz
hollywood-2009    undirected   4 ss      LAW/hollywood-2009
hugebubbles-00020 undirected   3 ss      DIMACS10/hugebubbles-00020
in-2004           directed     1 ss      LAW/in-2004
indochina-2004    directed    15 ss      LAW/indochina-2004
kron21            undirected   2 gen     -g 21
kron25            undirected  39 gen     -g 25
ogbn-products     undirected   5 ogb     http://snap.stanford.edu/ogb/data/nodeproppred/products.zip
pld-arc           directed    49 url     WDC_URL/pld-arc.gz
sd1-arc           directed   149 url     WDC_URL/sd1-arc.gz
soc-LiveJournal1  directed     5 ss      SNAP/soc-LiveJournal1
soc-Pokec         directed     2 url     SNAP_URL/soc-pokec-relationships.txt.gz
sx-stackoverflow  directed     3 ss      SNAP/sx-stackoverflow
twitter-rv        directed   112 ss      GAP/GAP-twitter
urand25           undirected  40 gen     -u 25
urand50M          undirected  74 uniform 50000000 1000000000
web-BerkStan      directed     1 ss      SNAP/web-BerkStan
web-Google        directed     1 ss      SNAP/web-Google
wiki-Talk         directed     1 url     SNAP_URL/wiki-Talk.txt.gz
wiki-topcats      directed     2 ss      SNAP/wiki-topcats
EOF
)
GRAPHS=${GRAPHS//SNAP_URL/$SNAP}; GRAPHS=${GRAPHS//WDC_URL/$WDC}

log() { echo "[$(date +%T)] $*"; }
present() {
  local G=$1 o
  for o in default random hubsort; do
    [ -s "$DIR/$G/$G.$o.sg" ] || return 1
    [ "${NO_WSG:-0}" = 1 ] || [ -s "$DIR/$G/$G.$o.weighted.wsg" ] || return 1
  done
}
fetch() {   # fetch <url> <file>: download unless already there
  [ -s "$2" ] && return 0
  log "  download $1"; curl -sfL --retry 3 -o "$2.part" "$1" && mv "$2.part" "$2"
}
tool() {    # tool <name>: build graphs/tools/<name> on first use
  [ -x "$TOOLS/$1" ] || g++ -O3 -std=c++17 -o "$TOOLS/$1" "$TOOLS/$1.cpp"
  echo "$TOOLS/$1"
}

# build <G> <kind> <method> <arg>: produce the prepare_graph.sh source for one graph, then run it
build() {
  local G=$1 KIND=$2 M=$3 A=$4 S=$DIR/$1/src SRC
  mkdir -p "$S"
  case $M in
    gen)     SRC="gen:$A" ;;
    url)     SRC=$S/$(basename "$A"); fetch "$A" "$SRC" ;;
    ss)      local n=${A#*/}; fetch "$SS/$A.tar.gz" "$S/$n.tar.gz"
             SRC=$S/$G.mtx; [ -s "$SRC" ] || tar -xOzf "$S/$n.tar.gz" "$n/$n.mtx" > "$SRC" ;;
    konect)  fetch "https://konect.unamur.be/files/download.tsv.$A.tar.bz2" "$S/$A.tar.bz2"
             SRC=$S/$G.txt; [ -s "$SRC" ] || tar -xOjf "$S/$A.tar.bz2" --wildcards "*/out.$A" > "$SRC" ;;
    ogb)     fetch "$A" "$S/$(basename "$A")"
             SRC=$S/$G.txt
             if [ ! -s "$SRC" ]; then local z=$S/$(basename "$A")
               unzip -p "$z" "$(unzip -Z1 "$z" | grep 'raw/edge.csv.gz$')" | zcat | tr ',' ' ' > "$SRC"; fi ;;
    uniform) SRC=$S/$G.el; [ -s "$SRC" ] || { log "  generate uniform $A"; "$(tool gen_uniform)" $A > "$SRC"; } ;;
    compact) local f=$S/$(basename "$A"); fetch "$A" "$f"
             SRC=$S/$G.el; [ -s "$SRC" ] || { log "  compact ids"; "$(tool compact_ids)" zcat "$f" > "$SRC"; } ;;
    *)       echo "unknown method $M"; return 1 ;;
  esac
  "$PREP" "$G" "$SRC" "$KIND" "$DIR"
  [ "${KEEP_SRC:-0}" = 1 ] || rm -rf "${S:?}"
}

if [ $LIST = 1 ]; then
  printf '%-18s %-10s %5s  %-8s %-8s %s\n' graph kind GB status method source
  while read -r G KIND GB M A; do
    st=missing; present "$G" && st=present
    printf '%-18s %-10s %5s  %-8s %-8s %s\n' "$G" "$KIND" "$GB" "$st" "$M" "$A"
  done <<< "$GRAPHS"
  exit 0
fi

[ -x "$ROOT/gapbs/converter" ] || { echo "run ./build.sh gapbs first (converter, reorderers)"; exit 1; }
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || { echo "-j needs a positive integer"; exit 1; }
STATUS=$(mktemp -d); trap 'rm -rf "$STATUS"' EXIT
# one_graph <G> <kind> <GB> <method> <arg>: build one graph, record OK/FAILED in $STATUS
one_graph() {
  local G=$1 GB=$3 M=$4 A=$5 out=""
  log "$G: missing, building (~${GB} GB) from $M $A"
  if [ "$JOBS" -gt 1 ]; then mkdir -p "$DIR/$G"; out=$DIR/$G/download.log; fi
  if ( build "$G" "$2" "$M" "$A" ) > "${out:-/dev/stdout}" 2>&1 < /dev/null; then
    log "$G: OK"; touch "$STATUS/$G.ok"
  else
    log "$G: FAILED (download kept in $DIR/$G/src${out:+; log: $out})"; touch "$STATUS/$G.failed"
  fi
}
todo=()
while read -r G KIND GB M A; do
  if [ ${#ONLY[@]} -gt 0 ] && [[ ! " ${ONLY[*]} " == *" $G "* ]]; then continue; fi
  if present "$G"; then log "$G: present"; continue; fi
  if [ "$MAXGB" -gt 0 ] && [ "$GB" -gt "$MAXGB" ]; then log "$G: missing, skipped (${GB} GB > --max-gb $MAXGB)"; continue; fi
  todo+=("$G")
  if [ $DRY = 1 ]; then log "$G: missing, would build (~${GB} GB) from $M $A"; continue; fi
  if [ "$JOBS" = 1 ]; then one_graph "$G" "$KIND" "$GB" "$M" "$A"; continue; fi
  while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n || true; done
  one_graph "$G" "$KIND" "$GB" "$M" "$A" &
done <<< "$GRAPHS"
wait
for G in "${ONLY[@]}"; do grep -q "^$G " <<< "$GRAPHS" || echo "not in the list: $G"; done
failed=$(cd "$STATUS" && ls -- *.failed 2>/dev/null | sed 's/\.failed$//' | tr '\n' ' ' || true)
nfail=$(wc -w <<< "$failed")
log "done: ${#todo[@]} missing, $nfail failed${failed:+ ($failed)}"
[ "$nfail" -eq 0 ]
