#!/usr/bin/env bash
# One Sniper + CacheSim run of a GAP ROI binary. Arguments are key=value, in any order:
#
#   app=     gapbs binary: pr_spmv_omp_dyn pr_spmv_omp pr_spmv pr_omp bfs_omp bc_omp cc_omp cc_sv_omp sssp_omp (required)
#   graph=   graph name under graphs/ (e.g. kron21, com-Orkut), g<N> / u<N> for a synthetic kron / uniform graph
#            of 2^N vertices, or a path to a .sg/.wsg file                                        (default kron21)
#   order=   ordering of a named graph: random | default | hubsort                                 (default random)
#   cores=   simulated cores = OpenMP threads                                                      (default 8)
#   cfg=     Sniper config in flex_snipersim/config, without .cfg                     (default cs_srrip64_16m_gdram)
#            P-OPT (a cfg with --replacement-policy popt, e.g. cs_popt64_16m_gdram) needs the annotated binary
#            (app=*_popt) and a graph file (not g<N>/u<N>): run.sh adds --popt-hooks --popt-graph <the graph>.
#   cs=      extra CacheSim options, appended to the cfg's caching_protocol/cachesim/args. CacheSim keeps the
#            last value of a repeated option, so these override the cfg (e.g. cs="--num-cache-sets 2048").
#   llc=     LLC capacity: per-core MB, scaled by cores (2 -> 2 MB per core: 1 core 2 MB, 8 cores 16 MB), or cfg to
#            keep the cfg's own size                                                                    (default 2)
#            Sets are computed at the cfg's ways (must come out a power of two). When the size differs from the cfg's,
#            the run name gets _llc<N>m (the cfg name's 2m/16m is then not the size).
#   sniper=  extra Sniper -g overrides, space-separated (e.g. sniper="perf_model/l1_dcache/cache_size=64")
#   appargs= extra arguments to the gapbs binary (default: -n 1, plus -i 1 for pr*/bc)
#   lib=     directory with libcachesim_embed.so                                     (default CacheSim/bin_lib)
#   snipersim= Sniper tree (run-sniper, config/) to run                                  (default flex_snipersim)
#   exp=     experiment (group) name                                                               (default misc)
#   name=    run name (default built from app, graph, order, cfg, cores and a hash of cs/sniper/appargs)
#   out=     output root; the run goes to <out>/<exp>/<name>                                       (default out)
#   force=1  rerun a finished run (one with status ok is otherwise skipped; failed/unfinished ones always rerun)
#   dry=1    print the command and exit
#
# Writes <out>/<exp>/<name>/{run.json,sniper.log,cachesim.out,sim.out,...}. run.json records the arguments, the
# command, the flex / CacheSim / flex_snipersim revisions, host, times and exit status. Exit status: 0 ok or
# skipped, 1 failed run, 2 usage error.
set -uo pipefail
FLEX=${FLEX:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}

die() { echo "run.sh: $*" >&2; exit 2; }

app= graph=kron21 order=random cores=8 cfg=cs_srrip64_16m_gdram cs= sniper= appargs=- lib=$FLEX/CacheSim/bin_lib llc=2
exp=misc name= out=$FLEX/out force=0 dry=0 snipersim=$FLEX/flex_snipersim
for kv in "$@"; do
    [[ $kv == *=* ]] || die "argument '$kv' is not key=value"
    k=${kv%%=*} v=${kv#*=}
    case $k in
        app|graph|order|cores|cfg|cs|sniper|appargs|lib|exp|name|out|force|dry|llc|snipersim) printf -v "$k" '%s' "$v" ;;
        *) die "unknown key '$k'" ;;
    esac
done
[[ -n $app ]] || die "app= is required"
[[ -x $FLEX/gapbs/$app ]] || die "no binary gapbs/$app (run ./build.sh gapbs)"
[[ $cores =~ ^[0-9]+$ ]] || die "cores=$cores is not a number"
snipersim=$(cd "$snipersim" 2>/dev/null && pwd) || die "no Sniper tree $snipersim"
cfgfile=$snipersim/config/$cfg.cfg
[[ -f $cfgfile ]] || die "no config $cfgfile"
[[ $out == /* ]] || out=$PWD/$out

# --- graph input -------------------------------------------------------------------------------------------------
weighted=0; [[ $app == sssp* ]] && weighted=1
if [[ $graph =~ ^([gu])([0-9]+)$ ]]; then
    input=(-${BASH_REMATCH[1]} "${BASH_REMATCH[2]}"); gtag=$graph
elif [[ $graph == */* || $graph == *.sg || $graph == *.wsg ]]; then
    [[ -f $graph ]] || die "no graph file $graph"
    input=(-f "$(cd "$(dirname "$graph")" && pwd)/$(basename "$graph")")
    gtag=$(basename "$graph"); gtag=${gtag%.*}
else
    if ((weighted)); then f=$FLEX/graphs/$graph/$graph.$order.weighted.wsg; else f=$FLEX/graphs/$graph/$graph.$order.sg; fi
    [[ -f $f ]] || die "no graph file $f (see download_graphs.sh / graphs/prepare_graph.sh)"
    input=(-f "$f"); gtag=$graph.$order
fi

# --- application arguments ---------------------------------------------------------------------------------------
if [[ $appargs == - ]]; then
    appargs="-n 1"; [[ $app == pr* || $app == bc* ]] && appargs+=" -i 1"
fi

# --- CacheSim arguments: the cfg's args (following #include), then cs= ------------------------------------------
cfg_args() {  # last caching_protocol/cachesim/args in $1 or the files it includes; includes come first
    local file=$1 line sect= val= inc
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $line =~ ^#include[[:space:]]+([^[:space:]]+) ]]; then
            inc=$(cfg_args "$(dirname "$file")/${BASH_REMATCH[1]}.cfg"); [[ -n $inc ]] && val=$inc
        elif [[ $line =~ ^[[:space:]]*\[([^]]*)\] ]]; then
            sect=${BASH_REMATCH[1]}
        elif [[ $sect == caching_protocol/cachesim && $line =~ ^[[:space:]]*args[[:space:]]*=[[:space:]]*\"(.*)\" ]]; then
            val=${BASH_REMATCH[1]}
        fi
    done < "$file"
    printf '%s' "$val"
}
base=$(cfg_args "$cfgfile")
# LLC size: llc= MB per core, as --num-cache-sets after the cfg's args and before cs= (so cs= can still override)
llc_tag= llc_cs=
if [[ $llc != cfg ]]; then
    [[ $llc =~ ^[0-9]+$ && $llc -gt 0 ]] || die "llc=$llc is not a whole number of MB per core (or cfg)"
    [[ -n $base ]] || die "llc= needs the cfg's caching_protocol/cachesim/args ($cfg has none; use llc=cfg)"
    ways=$(grep -oE -- '--num-cache-ways [0-9]+' <<<"$base" | tail -1 | awk '{print $2}')
    csets=$(grep -oE -- '--num-cache-sets [0-9]+' <<<"$base" | tail -1 | awk '{print $2}')
    [[ -n $ways && -n $csets ]] || die "llc=: $cfg does not give --num-cache-sets/--num-cache-ways"
    sets=$(( llc * cores * 1024 * 1024 / (64 * ways) ))
    (( sets > 0 && (sets & (sets - 1)) == 0 )) || die "llc=$llc x $cores cores at $ways ways = $sets sets, not a power of two"
    if (( sets != csets )); then
        llc_cs="--num-cache-sets $sets"; llc_tag=_llc$(( llc * cores ))m
    fi
fi
# P-OPT: its inputs come from the annotated binary's hooks; CacheSim builds the matrix from the run's graph file
popt_cs=
if [[ " $base $cs " =~ " --replacement-policy "+popt" " ]]; then
    [[ $app == *_popt ]] || die "P-OPT ($cfg${cs:+ / cs=}) needs the annotated binary (app=*_popt), not $app"
    [[ ${input[0]} == -f ]] || die "P-OPT needs a graph file (CacheSim builds the matrix from it), not graph=$graph"
    popt_cs="--popt-hooks --popt-graph ${input[1]}"
fi
gflags=()
if [[ -n $cs || -n $llc_cs || -n $popt_cs ]]; then
    [[ -n $base ]] || die "cs= given but $cfg has no caching_protocol/cachesim/args"
    gflags+=(-g "caching_protocol/cachesim/args=\"$base${llc_cs:+ $llc_cs}${popt_cs:+ $popt_cs}${cs:+ $cs}\"")
fi
for s in $sniper; do gflags+=(-g "$s"); done

# --- run directory -----------------------------------------------------------------------------------------------
if [[ -z $name ]]; then
    name=${app}_${gtag}_${cfg}_n$cores$llc_tag
    extra="$cs|$sniper|$appargs"
    [[ $extra != "||-n 1" && $extra != "||-n 1 -i 1" ]] && name+=_$(printf '%s' "$extra" | md5sum | cut -c1-8)
fi
dir=$out/$exp/$name

cmd=("$snipersim/run-sniper" --roi --no-cache-warming -n "$cores" -c "$cfg" -d "$dir" "${gflags[@]}"
     -- "$FLEX/gapbs/$app" "${input[@]}" $appargs)

if ((dry)); then printf '%q ' "${cmd[@]}"; echo; exit 0; fi

if [[ -f $dir/run.json ]] && ((!force)); then
    st=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status",""))' "$dir/run.json")
    if [[ $st == ok ]]; then echo "skip  $exp/$name (done)"; exit 0; fi
fi
rm -rf "$dir"; mkdir -p "$dir"

rev() {  # short revision of repo $1, -dirty if it has tracked changes (submodule moves ignored: recorded separately)
    local r; r=$(git -C "$1" rev-parse --short HEAD 2>/dev/null) || { echo unknown; return; }
    [[ -n $(git -C "$1" status --porcelain -uno --ignore-submodules=all 2>/dev/null) ]] && r+=-dirty
    echo "$r"
}

write_json() {  # status rc end wall
    RJ_STATUS=$1 RJ_RC=$2 RJ_END=$3 RJ_WALL=$4 python3 - "$dir/run.json" "${cmd[@]}" <<'EOF'
import json, os, sys
e = os.environ
j = {k: e["RJ_" + k.upper()] for k in
     ["app", "graph", "order", "cores", "cfg", "cs", "sniper", "appargs", "lib", "exp", "name", "llc", "snipersim"]}
j["cores"] = int(j["cores"])
j.update(cmd=sys.argv[2:], host=e["RJ_HOST"], start=e["RJ_START"], end=e["RJ_END"] or None,
         wall_s=int(e["RJ_WALL"]) if e["RJ_WALL"] else None, rc=int(e["RJ_RC"]) if e["RJ_RC"] else None,
         status=e["RJ_STATUS"],
         rev={"flex": e["RJ_REV_FLEX"], "CacheSim": e["RJ_REV_CS"], "flex_snipersim": e["RJ_REV_SNIPER"],
              "lib": e["RJ_REV_LIB"]})
tmp = sys.argv[1] + ".tmp"
with open(tmp, "w") as f:
    json.dump(j, f, indent=1)
os.replace(tmp, sys.argv[1])
EOF
}
export RJ_APP=$app RJ_GRAPH=$graph RJ_ORDER=$order RJ_CORES=$cores RJ_CFG=$cfg RJ_CS=$cs RJ_SNIPER=$sniper
export RJ_APPARGS=$appargs RJ_LIB=$lib RJ_LLC=$llc RJ_SNIPERSIM=$snipersim RJ_EXP=$exp RJ_NAME=$name RJ_HOST=$(hostname -s)
export RJ_START=$(date -Is) RJ_REV_FLEX=$(rev "$FLEX") RJ_REV_CS=$(rev "$FLEX/CacheSim")
export RJ_REV_SNIPER=$(rev "$snipersim") RJ_REV_LIB=$(rev "$lib")  # repo the CacheSim library was built in
write_json running "" "" ""

echo "run   $exp/$name"
t0=$(date +%s)
(
    source "$FLEX/env.sh"
    export SNIPER_SIM_LD_LIBRARY_PATH=$lib OMP_NUM_THREADS=$cores
    printf '%q ' "${cmd[@]}"; echo; echo
    exec "${cmd[@]}"
) > "$dir/sniper.log" 2>&1
rc=$?
[[ -f $dir/simulation/sim.out && ! -e $dir/sim.out ]] && ln -s simulation/sim.out "$dir/sim.out"
status=ok
((rc == 0)) && [[ -s $dir/cachesim.out && -f $dir/sim.out ]] || status=failed
write_json $status $rc "$(date -Is)" $(( $(date +%s) - t0 ))
echo "$status  $exp/$name ($(( $(date +%s) - t0 )) s)"
[[ $status == ok ]]
