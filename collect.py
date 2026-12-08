#!/usr/bin/env python3
"""Collect run.sh runs into a CSV, one row per run.

    ./collect.py [EXP_DIR ...] [-o out.csv]      (default: every experiment under out/; CSV to stdout)

Columns: the run.json arguments (exp, name, app, graph, order, cores, cfg, cs, sniper, appargs), status, wall_s,
revisions, then from simulation/sim.out the ROI time/instructions/cycles summed or maxed over cores, and from
cachesim.out the LLC size, hits, misses, MPKI, DRAM reads/writes, cache-to-cache reads and LLC dirty evictions.
Missing values are left empty (failed runs, runs without coherence, ...).
"""
import argparse, csv, json, re, sys
from pathlib import Path

FLEX = Path(__file__).resolve().parent
NUM = r"([-+0-9.eE]+)"


def first(pattern, text, conv=float):
    m = re.search(pattern, text)
    return conv(m.group(1)) if m else None


def sim_out(path):
    """Per-core rows of Sniper's sim.out: '  Instructions | v | v ...'."""
    r = {}
    if not path.exists():
        return r
    rows = {}
    for line in path.read_text(errors="replace").splitlines():
        if "|" not in line:
            continue
        key, *vals = [c.strip() for c in line.split("|")]
        try:
            rows.setdefault(key, [float(v) for v in vals if v != ""])
        except ValueError:
            pass
    if rows.get("Time (ns)"):
        r["roi_time_ns"] = max(rows["Time (ns)"])
    if rows.get("Instructions"):
        r["instructions"] = sum(rows["Instructions"])
    if rows.get("Cycles"):
        r["cycles"] = max(rows["Cycles"])
    if r.get("instructions") and r.get("cycles"):
        r["ipc"] = r["instructions"] / r["cycles"]
    return r


def cachesim_out(path):
    r = {}
    if not path.exists():
        return r
    t = path.read_text(errors="replace")
    llc = t[t.find("Cache LLC"):] if "Cache LLC" in t else ""
    r["llc_kb"] = first(r"cache size:\s*" + NUM + r"\s*KB", llc)
    r["llc_hits"] = first(r"\bhits:\s*" + NUM, llc, int)
    r["llc_misses"] = first(r"\bmiss:\s*" + NUM, llc, int)
    r["llc_accesses"] = first(r"\baccesses:\s*" + NUM, llc, int)
    r["llc_mpki"] = first(r"MPKI\s+" + NUM, llc)
    r["dram_reads"] = first(r"DRAM[^\n]*?\breads\s+" + NUM, t, int)
    r["dram_writes"] = first(r"DRAM[^\n]*?\bwrites\s+" + NUM, t, int)
    r["dram_avg_read_lat"] = first(r"DRAM[^\n]*?avg read latency\s*:?\s*" + NUM, t)
    r["c2c_reads"] = first(r"cache-to-cache reads\s*:?\s*" + NUM, t, int)
    r["dirty_evict_full"] = first(r"dirty evictions:\s*full-line\s+" + NUM, t, int)
    r["dirty_evict_partial"] = first(r"partial-line\s+" + NUM, t, int)
    return r


ARGS = ["exp", "name", "app", "graph", "order", "cores", "cfg", "cs", "sniper", "appargs"]
META = ["status", "wall_s", "host", "start", "rev_flex", "rev_CacheSim", "rev_flex_snipersim", "rev_lib"]
STATS = ["roi_time_ns", "instructions", "cycles", "ipc", "llc_kb", "llc_accesses", "llc_hits", "llc_misses",
         "llc_mpki", "dram_reads", "dram_writes", "dram_avg_read_lat", "c2c_reads", "dirty_evict_full",
         "dirty_evict_partial"]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("dirs", nargs="*", type=Path, help="experiment dirs (out/<exp>) or run dirs")
    ap.add_argument("-o", "--output", help="CSV file (default stdout)")
    a = ap.parse_args()
    dirs = a.dirs or [FLEX / "out"]
    runs = sorted({j.parent for d in dirs for j in ([d / "run.json"] if (d / "run.json").exists()
                                                       else d.rglob("run.json"))})
    rows = []
    for d in runs:
        j = json.loads((d / "run.json").read_text())
        row = {k: j.get(k) for k in ARGS + ["status", "wall_s", "host", "start"]}
        for k, v in (j.get("rev") or {}).items():
            row["rev_" + k] = v
        sim = d / "simulation" / "sim.out"
        row.update(sim_out(sim if sim.exists() else d / "sim.out"))
        row.update(cachesim_out(d / "cachesim.out"))
        rows.append(row)
    f = open(a.output, "w", newline="") if a.output else sys.stdout
    w = csv.DictWriter(f, fieldnames=ARGS + META + STATS, extrasaction="ignore")
    w.writeheader()
    w.writerows(rows)
    if a.output:
        f.close()
        print(f"{len(rows)} runs -> {a.output}", file=sys.stderr)


if __name__ == "__main__":
    main()
