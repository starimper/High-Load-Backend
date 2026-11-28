"""Reads pgbench -l logs (results/raw/<label>.log*) and prints/appends percentile rows.
Log line: client_id transaction_no time_us script_no epoch_s epoch_us [schedule_lag_us]; time is measured from the scheduled
start when -R is used (checked in the report). Reads = scripts 0..2 (mixed/reads) ; writes = script 3 (mixed) or 0 (writes-only)."""
import glob, sys, csv, os

RAW = "/mnt/user-data/outputs/sis3/results/raw"

def pct(sorted_vals, p):
    if not sorted_vals: return float("nan")
    i = max(0, min(len(sorted_vals) - 1, int(-(-p / 100 * len(sorted_vals) // 1)) - 1))
    return sorted_vals[i]

def load(label):
    rows = []
    for f in glob.glob(f"{RAW}/{label}.log*"):
        with open(f) as fh:
            for line in fh:
                p = line.split()
                if len(p) < 6: continue
                t = int(p[5]) * 1e-6 + int(p[4])  # completion time (s)
                rows.append((t, int(p[3]), int(p[2]) / 1000.0, int(p[6]) / 1000.0 if len(p) > 6 else 0.0))
    rows.sort()
    return rows

TRIM_S = 10.0  # the first 10 s of every run (connection start-up, cold prepared statements) are not counted

def summarize(label, mode, duration, trim=TRIM_S):
    rows = load(label)
    if rows and trim:
        t0 = rows[0][0]
        rows = [r for r in rows if r[0] - t0 >= trim]
        duration = max(1.0, duration - trim)
    out = []
    groups = {"read": [r for r in rows if (r[1] <= 2 if mode != "writes" else False)],
              "write": [r for r in rows if (r[1] == 3 if mode == "mixed" else (r[1] == 0 if mode == "writes" else False))]}
    for op, g in groups.items():
        if not g: continue
        lat = sorted(r[2] for r in g)
        lag = sorted(r[3] for r in g)
        out.append(dict(label=label, op=op, n=len(g), tps=round(len(g) / duration, 1), mean_ms=round(sum(lat) / len(lat), 3),
                        p50_ms=round(pct(lat, 50), 3), p95_ms=round(pct(lat, 95), 3), p99_ms=round(pct(lat, 99), 3),
                        max_ms=round(lat[-1], 3), lag_p99_ms=round(pct(lag, 99), 3)))
    return out

if __name__ == "__main__":
    label, mode, duration = sys.argv[1], sys.argv[2], float(sys.argv[3])
    res = summarize(label, mode, duration)
    path = "/mnt/user-data/outputs/sis3/results/summary.csv"
    new = not os.path.exists(path)
    with open(path, "a", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(res[0].keys()) if res else ["label"])
        if new and res: w.writeheader()
        for r in res: w.writerow(r)
    for r in res: print(r)
