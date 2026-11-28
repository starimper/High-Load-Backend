"""p95/p99 of reads in 5-second windows of one pgbench run (used by the cleanup experiment). Usage: windows.py <label> <csv_out>"""
import sys, csv, os
sys.path.insert(0, os.path.dirname(__file__))
from analyze import load, pct
label, out = sys.argv[1], sys.argv[2]
rows = [r for r in load(label) if r[1] <= 2]
t0 = rows[0][0]
buckets = {}
for t, s, lat, lag in rows:
    buckets.setdefault(int((t - t0) // 5) * 5, []).append(lat)
new = not os.path.exists(out)
with open(out, "a", newline="") as f:
    w = csv.writer(f)
    if new: w.writerow(["label", "window_start_s", "n", "p50_ms", "p95_ms", "p99_ms", "max_ms"])
    for k in sorted(buckets):
        v = sorted(buckets[k])
        w.writerow([label, k, len(v), round(pct(v, 50), 3), round(pct(v, 95), 3), round(pct(v, 99), 3), round(v[-1], 3)])
