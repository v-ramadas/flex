#!/usr/bin/env bash
# Run a list of run.sh runs, N at a time.
#
#   ./sweep.sh LIST [-j N] [key=value ...]
#
# LIST has one run per line, as run.sh key=value arguments; '#' starts a comment, blank lines are skipped.
# key=value arguments on the sweep.sh command line are defaults that a line can override (e.g. exp=, cfg=, out=).
# Values with spaces are quoted as in the shell:  app=bfs_omp graph=com-Orkut cs="--num-cache-sets 2048"
# Runs that already finished (status ok) are skipped, so rerunning a sweep resumes it. Logs: <out>/<exp>/<name>/.
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
[[ $# -ge 1 && -f $1 ]] || usage
list=$1; shift
jobs=1 defaults=()
while (($#)); do
    case $1 in
        -j) jobs=$2; shift 2 ;;
        -j*) jobs=${1#-j}; shift ;;
        *=*) defaults+=("$1"); shift ;;
        *) usage ;;
    esac
done

runs=()
while IFS= read -r line || [[ -n $line ]]; do
    line=${line%%#*}
    [[ $line =~ [^[:space:]] ]] && runs+=("$line")
done < "$list"
echo "sweep: ${#runs[@]} runs from $list, $jobs at a time"

ok=0 bad=0 failed=()
reap() {  # wait for one job; count it
    local pid
    wait -n -p pid; local rc=$?
    if ((rc == 0)); then ((ok++)); else ((bad++)); failed+=("${line_of[$pid]}"); fi
    unset "line_of[$pid]"
}
declare -A line_of
for line in "${runs[@]}"; do
    eval "args=($line)" || { echo "sweep: cannot parse: $line" >&2; ((bad++)); failed+=("$line"); continue; }
    "$HERE/run.sh" "${defaults[@]}" "${args[@]}" &
    line_of[$!]=$line
    ((${#line_of[@]} >= jobs)) && reap
done
while ((${#line_of[@]})); do reap; done

echo "sweep: $ok ok/skipped, $bad failed"
for l in "${failed[@]}"; do echo "  failed: $l"; done
((bad == 0))
