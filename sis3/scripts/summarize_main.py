"""Builds results/summary_main.csv from the raw pgbench logs of run_main.sh (first 10 s of every run are trimmed)."""
import csv, os, sys
sys.path.insert(0, os.path.dirname(__file__))
from analyze import summarize
RUNS = []
for v in ("v1", "p31", "p6"):
    RUNS += [(f"{v}_nfr", "mixed", 90, 10), (f"{v}_peak", "mixed", 90, 10), (f"{v}_sat_reads", "reads", 45, 10), (f"{v}_sat_writes", "writes", 45, 10)]
RUNS += [("v0_sat_reads", "reads", 60, 10), ("v0_sat_writes", "writes", 60, 10), ("v0_nfr", "mixed", 40, 0)]
rows = []
for label, mode, dur, trim in RUNS:
    rows += summarize(label, mode, dur, trim)
with open("/mnt/user-data/outputs/sis3/results/summary_main.csv", "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=list(rows[0])); w.writeheader(); w.writerows(rows)
for r in rows: print({k: r[k] for k in ("label", "op", "n", "tps", "p50_ms", "p95_ms", "p99_ms", "max_ms")})
