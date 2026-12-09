#!/usr/bin/env python3
"""Collect run.sh runs into a CSV, one row per run.

    ./collect.py [EXP_DIR ...] [-o out.csv]      (default: every experiment under out/; CSV to stdout)

    ./collect.py out/multicore --baseline cs_srrip64_16m_gdram -o out.csv
                                                 (adds speedup and LLC MPKI reduction vs that cfg)

Columns: the run.json arguments (exp, name, app, graph, order, cores, cfg, cs, sniper, appargs); the effective
CacheSim configuration (the YAML named by --config, overridden by the arguments the run printed in cachesim.out,
last value wins): policy, block size, LLC sets/ways/MB, 8B ways per set, insertion, iso-area, dueling, tag BDI,
L1D/L2, DRAM model, coherence, line writeback, and cs_other = any argument not mapped to a column; then LLC MPKI and
ROI time (and speedup / MPKI reduction with --baseline); then status, wall_s, revisions and the remaining stats
(ROI instructions/cycles from simulation/sim.out, LLC hits/misses, DRAM traffic, c2c reads, dirty evictions).
Missing values are left empty (failed runs, runs without coherence, ...).
"""
import argparse, csv, json, re, shlex, sys
from pathlib import Path

try:
    import yaml
except ImportError:
    yaml = None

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
    r.update(config(t))
    return r


# CacheSim flag -> (column, YAML path). Flags without a value are booleans.
FLAGS = {
    "--replacement-policy": ("policy", "llc.replacement_policy"),
    "--cache-block-size": ("block_size", "llc.block_size"),
    "--num-cache-sets": ("llc_sets", "llc.sets"),
    "--num-cache-ways": ("llc_ways", "llc.ways"),
    "--insertion-policy": ("insertion", "llc.insertion_policy"),
    "--no-iso-area": ("no_iso_area", "llc.no_iso_area"),
    "--set-dueling": ("set_dueling", "set_dueling.enabled"),
    "--dueling-mode": ("dueling_mode", "set_dueling.mode"),
    "--tag-bdi-bases": ("tag_bdi_bases", "llc.tag_bdi.bases"),
    "--l1-sets": ("l1d_sets", "l1d.sets"),
    "--l1-ways": ("l1d_ways", "l1d.ways"),
    "--l2": ("l2", "l2.enabled"),
    "--dram-model": ("dram_model", "memory.model"),
    "--dram-latency": ("dram_latency_ns", "memory.latency_ns"),
    "--dram-bandwidth": ("dram_bw_gbs", "memory.per_controller_bandwidth"),
    "--dram-controllers": ("dram_controllers", "memory.num_controllers"),
    "--dram-controllers-interleaving": ("dram_ctrl_interleave", "memory.controllers_interleaving"),
    "--dram-queue-enabled": ("dram_queue", "memory.queue_enabled"),
    "--dram-queue-model": ("dram_queue_model", "memory.queue_model"),
    "--coherence": ("coherence", "coherence.protocol"),
    "--llc-line-writeback": ("line_writeback", "memory.llc_line_writeback"),
}
BOOL_FLAGS = {"--no-iso-area", "--set-dueling", "--l2", "--llc-line-writeback"}
VALUE_FLAGS_IGNORED = {"--config"}   # consumed: the YAML itself
DEFAULTS = {"coherence": "mesi", "line_writeback": False}
CONFIG = ["policy", "block_size", "llc_mb", "llc_sets", "llc_ways", "llc_8b_ways", "insertion", "iso_area", "dueling",
          "tag_bdi_bases", "l1d_kb", "l2", "dram_model", "dram_latency_ns", "dram_bw_gbs", "dram_controllers",
          "dram_queue", "coherence", "line_writeback", "cs_other"]


def yget(d, path):
    for k in path.split("."):
        if not isinstance(d, dict) or k not in d:
            return None
        d = d[k]
    return d


def config(text):
    """Effective CacheSim config from the 'Embedded: ... args: ...' line of cachesim.out."""
    m = re.search(r"^Embedded:.*?args:\s*(.*)$", text, re.M)
    if not m:
        return {}
    toks = shlex.split(m.group(1))
    given, other, ycfg = {}, [], {}
    i = 0
    while i < len(toks):
        t = toks[i]
        nxt = toks[i + 1] if i + 1 < len(toks) and not toks[i + 1].startswith("--") else None
        if t in BOOL_FLAGS:
            given[t] = True if nxt is None or nxt.lower() in ("1", "true", "yes", "on") else False
            i += 1 if nxt is None else 2
        elif t in FLAGS or t in VALUE_FLAGS_IGNORED:
            if t == "--config" and nxt and yaml:
                try:
                    ycfg = yaml.safe_load(open(nxt)) or {}
                except OSError:
                    pass
            if t in FLAGS:
                given[t] = nxt   # last value wins
            i += 2 if nxt is not None else 1
        else:
            other.append(t if nxt is None else f"{t} {nxt}")
            i += 2 if nxt is not None else 1
    c = {}
    for flag, (col, ypath) in FLAGS.items():
        v = given[flag] if flag in given else yget(ycfg, ypath)
        if v is None and col in DEFAULTS:
            v = DEFAULTS[col]
        if flag in BOOL_FLAGS and flag not in given and v is None:
            v = False
        c[col] = v
    num = lambda v: float(v) if v not in (None, "") else None
    sets, ways = num(c["llc_sets"]), num(c["llc_ways"])
    c["llc_mb"] = sets * ways * 64 / 2**20 if sets and ways else None
    l1s, l1w = num(c.pop("l1d_sets")), num(c.pop("l1d_ways"))
    c["l1d_kb"] = l1s * l1w * 64 / 1024 if l1s and l1w else None
    c["iso_area"] = not c.pop("no_iso_area")
    c["dueling"] = (c["dueling_mode"] or "on") if str(c["set_dueling"]).lower() in ("true", "1") else "off"
    c["dram_queue"] = (c["dram_queue_model"] or "on") if str(c["dram_queue"]).lower() in ("true", "1") else "off"
    b = re.search(r"8B LLC sets get (\d+) ways", text)
    c["llc_8b_ways"] = int(b.group(1)) if b and str(c["block_size"]) == "8" else None
    c["cs_other"] = " ".join(other)
    return c


ARGS = ["exp", "name", "app", "graph", "order", "cores", "cfg", "cs", "sniper", "appargs"]
META = ["status", "wall_s", "host", "start", "rev_flex", "rev_CacheSim", "rev_flex_snipersim", "rev_lib"]
KEY = ["llc_mpki", "roi_time_ns"]
STATS = ["instructions", "cycles", "ipc", "llc_kb", "llc_accesses", "llc_hits", "llc_misses", "dram_reads", "dram_writes", "dram_avg_read_lat", "c2c_reads", "dirty_evict_full",
         "dirty_evict_partial"]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("dirs", nargs="*", type=Path, help="experiment dirs (out/<exp>) or run dirs")
    ap.add_argument("-o", "--output", help="CSV file (default stdout)")
    ap.add_argument("--baseline", metavar="CFG", help="add speedup (baseline ROI time / time) and llc_mpki_reduction_pct "
                    "(100 * (1 - MPKI / baseline MPKI)) vs the run with this cfg (and empty cs) for the same app, graph, "
                    "order, cores, appargs and sniper overrides")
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
    key = KEY
    if a.baseline:
        match = lambda r: tuple(str(r.get(k)) for k in ("app", "graph", "order", "cores", "appargs", "sniper"))
        base = {match(r): r for r in rows if r.get("cfg") == a.baseline and not r.get("cs") and r.get("status") == "ok"}
        for r in rows:
            b = base.get(match(r))
            if b and r.get("roi_time_ns") and b.get("roi_time_ns"):
                r["speedup"] = b["roi_time_ns"] / r["roi_time_ns"]
            if b and r.get("llc_mpki") is not None and b.get("llc_mpki"):
                r["llc_mpki_reduction_pct"] = 100 * (1 - r["llc_mpki"] / b["llc_mpki"])
        key = KEY + ["speedup", "llc_mpki_reduction_pct"]
    f = open(a.output, "w", newline="") if a.output else sys.stdout
    w = csv.DictWriter(f, fieldnames=ARGS + CONFIG + key + META + STATS, extrasaction="ignore")
    w.writeheader()
    w.writerows(rows)
    if a.output:
        f.close()
        print(f"{len(rows)} runs -> {a.output}", file=sys.stderr)


if __name__ == "__main__":
    main()
