"""Charts for the SIS #3 report. Reads only results/*.csv."""
import csv, collections, os
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
R = os.path.join(os.path.dirname(__file__), "..", "results"); C = os.path.join(os.path.dirname(__file__), "..", "charts")
plt.rcParams.update({"font.size": 10, "axes.spines.top": False, "axes.spines.right": False, "figure.dpi": 150})
BLUE, ORANGE, GREY, GREEN = "#2a6fbb", "#d9822b", "#8a8f98", "#3a9d5d"
S = {(r["label"], r["op"]): r for r in csv.DictReader(open(f"{R}/summary.csv"))}
M = {(r["label"], r["op"]): r for r in csv.DictReader(open(f"{R}/summary_main.csv"))}
for _k, _v in S.items(): M.setdefault(_k, _v)  # h16 rows live in summary.csv; trimmed main rows win

# 1. EXPLAIN execution times, V0 vs V1 (values copied from results/explain/*.txt)
q = ["GET hit", "GET miss", "GET expired", "idem lookup", "idem claim\n(UPDATE)"]
v0 = [902.4, 653.6, 857.8, 82.2, 36.3]; v1 = [0.225, 0.137, 0.121, 0.230, 0.061]
fig, ax = plt.subplots(figsize=(7, 3.4)); x = range(len(q))
ax.bar([i - .2 for i in x], v0, .4, label="V0 (no lookup index)", color=GREY); ax.bar([i + .2 for i in x], v1, .4, label="V1 (primary key = lookup key)", color=BLUE)
ax.set_yscale("log"); ax.set_xticks(list(x)); ax.set_xticklabels(q); ax.set_ylabel("EXPLAIN ANALYZE execution time, ms (log)"); ax.legend(frameon=False)
fig.tight_layout(); fig.savefig(f"{C}/explain_v0_v1.png"); plt.close(fig)

# 2. pooling
cl = [1, 2, 4, 8, 16, 32, 64, 128, 256]
d = [S[(f"pool_direct_c{c}", "read")] for c in cl]
b = [(c, S[(f"bouncer_c{c}", "read")]) for c in (16, 64, 256, 512)]
fig, (a1, a2) = plt.subplots(1, 2, figsize=(9, 3.4))
a1.plot(cl, [float(r["tps"]) for r in d], "o-", color=BLUE, label="direct, 1 connection per client"); a1.plot([c for c, _ in b], [float(r["tps"]) for _, r in b], "s-", color=ORANGE, label="through PgBouncer (16 server conns)")
a1.set_xscale("log", base=2); a1.set_xlabel("concurrent clients"); a1.set_ylabel("reads / second (max)"); a1.legend(frameon=False, fontsize=8)
a2.plot(cl, [float(r["p99_ms"]) for r in d], "o-", color=BLUE); a2.plot([c for c, _ in b], [float(r["p99_ms"]) for _, r in b], "s-", color=ORANGE)
a2.set_xscale("log", base=2); a2.set_yscale("log"); a2.set_xlabel("concurrent clients"); a2.set_ylabel("p99 latency, ms (log)")
fig.tight_layout(); fig.savefig(f"{C}/pooling.png"); plt.close(fig)

# 3. cleanup timeline
by = collections.defaultdict(list)
for r in csv.DictReader(open(f"{R}/cleanup_windows.csv")): by[r["label"]].append(r)
fig, ax = plt.subplots(figsize=(7.5, 3.5))
for lab, name, col in (("cleanup_v1_big", "one big DELETE", "#c0392b"), ("cleanup_v1_batch", "DELETE in batches of 5,000", ORANGE), ("cleanup_p31_drop", "DROP PARTITION (daily)", GREEN)):
    ax.plot([int(r["window_start_s"]) + 2.5 for r in by[lab]], [float(r["p99_ms"]) for r in by[lab]], "o-", ms=3, label=name, color=col)
ax.axvline(20, color=GREY, ls="--", lw=1); ax.text(20.5, 2000, "cleanup starts", color=GREY, fontsize=8)
ax.set_yscale("log"); ax.set_xlabel("seconds since start of the run"); ax.set_ylabel("read p99 per 5 s window, ms (log)"); ax.legend(frameon=False, fontsize=8)
fig.tight_layout(); fig.savefig(f"{C}/cleanup_timeline.png"); plt.close(fig)

# 4. partition variants
labs = [("v1", "V1\nnot partitioned"), ("h16", "H16\nhash, 16"), ("p6", "P6\nweekly"), ("p31", "P31\ndaily")]
fig, (a1, a2) = plt.subplots(1, 2, figsize=(9, 3.3))
a1.bar([n for _, n in labs], [float(M[(f"{l}_nfr", "read")]["p99_ms"]) for l, _ in labs], color=[BLUE, GREEN, ORANGE, GREY]); a1.set_ylabel("read p99 at 1,000 reads/s, ms")
a2.bar([n for _, n in labs], [float(M[(f"{l}_sat_reads", "read")]["tps"]) for l, _ in labs], color=[BLUE, GREEN, ORANGE, GREY]); a2.set_ylabel("max reads / second")
fig.tight_layout(); fig.savefig(f"{C}/partitions.png"); plt.close(fig)
print("charts ok")
