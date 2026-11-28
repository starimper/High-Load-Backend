"""Builds SIS3_Report.docx from results/*.csv + charts. Numbers in tables are read from the CSV files."""
import csv, os
from docx import Document
from docx.shared import Pt, Cm, RGBColor
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.oxml.ns import qn
from docx.oxml import OxmlElement
B = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."); R = f"{B}/results"; C = f"{B}/charts"
S = {(r["label"], r["op"]): r for r in csv.DictReader(open(f"{R}/summary.csv"))}
M = {(r["label"], r["op"]): r for r in csv.DictReader(open(f"{R}/summary_main.csv"))}
for _k, _v in S.items(): M.setdefault(_k, _v)  # h16/v1b rows live in summary.csv; trimmed main rows win
CL = {r["label"]: r for r in csv.DictReader(open(f"{R}/cleanup.csv"))}
def f(x):
    x = float(x); return f"{x:,.0f}" if x >= 1000 else (f"{x:.1f}" if x >= 10 else f"{x:.2f}")

doc = Document()
st = doc.styles["Normal"]; st.font.name = "Calibri"; st.font.size = Pt(10.5)
for s in doc.sections: s.left_margin = s.right_margin = Cm(2); s.top_margin = s.bottom_margin = Cm(2)
def H(t, l=1): doc.add_heading(t, level=l)
def P(t, bold=False, italic=False):
    p = doc.add_paragraph(); r = p.add_run(t); r.bold = bold; r.italic = italic; return p
def BL(items):
    for t in items: doc.add_paragraph(t, style="List Bullet")
def shade(cell, color):
    tcPr = cell._tc.get_or_add_tcPr(); sh = OxmlElement("w:shd"); sh.set(qn("w:val"), "clear"); sh.set(qn("w:fill"), color); tcPr.append(sh)
def T(head, rows, widths=None):
    t = doc.add_table(rows=1, cols=len(head)); t.style = "Table Grid"
    for i, h in enumerate(head):
        c = t.rows[0].cells[i]; c.text = ""; r = c.paragraphs[0].add_run(h); r.bold = True; r.font.size = Pt(9); shade(c, "DCE6F2")
    for row in rows:
        cells = t.add_row().cells
        for i, v in enumerate(row):
            cells[i].text = ""; r = cells[i].paragraphs[0].add_run(str(v)); r.font.size = Pt(9)
            if i > 0: cells[i].paragraphs[0].alignment = WD_ALIGN_PARAGRAPH.RIGHT
    if widths:
        for row in t.rows:
            for i, w in enumerate(widths): row.cells[i].width = Cm(w)
    doc.add_paragraph()
def IMG(name, w=15): doc.add_picture(f"{C}/{name}", width=Cm(w)); doc.paragraphs[-1].alignment = WD_ALIGN_PARAGRAPH.CENTER
def m(l, op, k): return f(M[(l, op)][k])
def s(l, op, k): return f(S[(l, op)][k])

doc.add_heading("SIS #3: Database tuning for the Pastebin service", 0)
P("System Design, KBTU. Based on github.com/starimper/High-Load-Backend. Benchmark scripts, SQL and results are included in the companion sis3 task directory. Student name / group: ________", italic=True)

H("1. Summary")
P("I took the storage layer of the Pastebin design (SIS #1) and the PostgreSQL code from SIS #2, and tuned it step by step on a real PostgreSQL 16 server. "
  "Every number below was measured with pgbench (p50/p95/p99 from per-transaction logs). The companion sis3 task directory contains the SQL, scripts, plans and summary CSVs; raw per-transaction logs are not included, so the summaries are reproducible from the existing logs only when those logs are available.")
T(["", "V0: naive schema", "V1: tuned schema + indexes", "Change"],
  [["Reads/s the database can sustain", m("v0_sat_reads", "read", "tps"), m("v1_sat_reads", "read", "tps"), "about 10,000x"],
   ["Read p95 / p99 at 1,000 reads/s (NFR load)", f"{m('v0_nfr','read','p95_ms')} / {m('v0_nfr','read','p99_ms')} ms", f"{m('v1_nfr','read','p95_ms')} / {m('v1_nfr','read','p99_ms')} ms", "overloaded -> healthy"],
   ["Write p95 / p99 at 50 writes/s", f"{m('v0_nfr','write','p95_ms')} / {m('v0_nfr','write','p99_ms')} ms", f"{m('v1_nfr','write','p95_ms')} / {m('v1_nfr','write','p99_ms')} ms", "overloaded -> healthy"],
   ["Read p95 / p99 at peak (3,000 reads/s + 150 writes/s)", "cannot run", f"{m('v1_peak','read','p95_ms')} / {m('v1_peak','read','p99_ms')} ms", "-"]],
  [6.2, 3.6, 4, 3.2])
P("Honest reading of this table: V0 is a deliberately naive baseline (no index on the column that every GET filters by), so the 10,000x gain is real but is the gain of fixing an obvious mistake, not a clever trick. "
  "The more interesting parts are the trade-offs that came after it: partitioning (helps cleanup, hurts reads), connection pooling (a big gain only when there are many clients) and read replicas (scale reads, but with stale data and a cost for synchronous replication).")
P("What I recommend for production: V1 (non-partitioned, primary key = paste key), an async read replica when read capacity or failover needs justify one, and PgBouncer when many app instances or short-lived clients need connection multiplexing. Add partitioning only when cleanup costs justify its read and uniqueness trade-offs. Section 9 explains why.", bold=True)

H("2. Workload and how I measured")
BL(["Workload from SIS #1/#2: GET by key (hit, 404, expired-but-not-yet-deleted), create with an idempotency key (3 statements), cleanup of expired snippets and of idempotency keys older than 24 h.",
    "Load levels from the NFR: 1,000 reads/s + 50 writes/s (normal), 3,000 + 150 (peak). pgbench runs open-loop (-R): requests arrive on a schedule, so a slow database builds a queue. The per-transaction latency used for p50/p95/p99 is measured from scheduled start and includes schedule lag; the CSV also reports p99 schedule lag separately.",
    "Data: 2,000,000 live snippets (bodies log-normal, median 0.8 KB, mean 1.7 KB, max 64 KB), plus an expired backlog and 500,000 idempotency keys. TTL mix 5% 10 min / 15% 1 h / 40% 1 d / 25% 7 d / 15% 30 d.",
    "Same postgresql.conf for all variants (shared_buffers 768 MB, work_mem 16 MB, fsync and synchronous_commit on). The only thing that changes between runs is the schema or the topology.",
    "Main schema load runs lasted 90 s at normal/peak rates and 45 s for saturation; the first 10 s were trimmed from those summaries (80 s and 35 s retained). V0 normal load lasted 40 s and was not trimmed because only 3 writes completed. Cleanup tests monitored reads for 60 s, with cleanup starting at 20 s; their 5-second windows include the full run.",
    "Everything runs in one 2-CPU / 8 GB sandbox: PostgreSQL pinned to CPU 0, pgbench free to use both. So absolute numbers are not what a real server would give. What is meaningful is the ratio between variants measured the same way."])

H("3. Schema and indexes (V0 -> V1)")
P("V0 is what a first draft looks like: a surrogate bigserial id as primary key, paste_key just a column, no secondary index. V1 changes three groups of things (3.1-3.3). Each one is explained with the measured effect where I could measure it.")
H("3.1 Primary key = the lookup key", 2)
P("Every GET is WHERE paste_key = $1 AND expires_at > now(). In V0 there is no index on paste_key, so PostgreSQL scans all 2.3 million heap rows for one lookup (Parallel Seq Scan, 222,615 8 KB buffers, about 1.7 GiB of heap pages touched; the full relation including TOAST occupies about 2.9 GB). In V1 paste_key itself is the primary key, so the same query is one index descent: 2-4 buffer pages. "
  "I removed the surrogate id on purpose: it would be an extra column and an extra index that nothing queries.")
IMG("explain_v0_v1.png", 14)
T(["Query (EXPLAIN ANALYZE)", "V0 time", "V0 plan", "V1 time", "V1 plan"],
  [["Q1 GET existing", "902 ms", "Parallel Seq Scan, 222k pages", "0.225 ms", "Index Scan snippets_pkey, 4 pages"],
   ["Q2 GET missing", "654 ms", "Parallel Seq Scan", "0.137 ms", "Index Scan, 3 pages"],
   ["Q3 GET expired", "858 ms", "Parallel Seq Scan", "0.121 ms", "Index Scan, 4 pages"],
   ["Q4 idempotency lookup", "82 ms", "Parallel Seq Scan", "0.230 ms", "Index Scan idempotency_keys_pkey"],
   ["Q5 step 3 idempotency claim UPDATE", "36 ms", "Seq Scan 9,616 pages", "0.061 ms", "Index Scan"]], [4.2, 1.8, 4.4, 1.8, 5])
P("Plan excerpt, V0 point lookup (same query as Q1):")
P("Gather (actual time=542.775..887.049 rows=1)\n  -> Parallel Seq Scan on snippets (actual time=724.385..835.056 rows=0 loops=3)\n       Filter: paste_key = 'rReClncs' AND expires_at > now()\n       Rows Removed by Filter: 766,666 per worker\n       Buffers: shared hit=60,715 read=161,900 dirtied=44,821 written=44,623\nPlanning Time: 1.864 ms; Execution Time: 902.442 ms")
P("Plan excerpt, V1 point lookup:")
P("Index Scan using snippets_pkey on snippets (actual time=0.210..0.211 rows=1)\n  Index Cond: paste_key = 'rReClncs'\n  Filter: expires_at > now()\n  Buffers: shared hit=2 read=2\nPlanning Time: 0.900 ms; Execution Time: 0.225 ms")
P("Caveat on Q1: the V0 902 ms was partly a cold cache (161,900 pages read from disk); Q2 and Q3 are the fairer comparison (about 650-860 ms). Even warm, a full scan of a 3 GB table is far too slow for a 1,000 req/s service.", italic=True)
H("3.2 A secondary index on expires_at", 2)
P("The cleanup job needs 'all rows with expires_at <= now()'. The index makes that lookup precise (Index Scan instead of reading the whole table). It costs about 156 MB and a little write time. "
  "Honest result: for a huge one-shot DELETE the index barely matters (V0 4.5 s with a Seq Scan, V1 3.6 s with the index) because most of the time is spent deleting rows and updating indexes, not finding them. The index pays off when cleanup runs often and deletes few rows each time.")
H("3.3 Idempotency table: fixed-size columns, HOT updates, aggressive autovacuum", 2)
P("The idempotency row is written once and updated once (paste_key is filled in after the snippet is created). With fillfactor 85 each page keeps 15% free space so that update stays on the same page (a HOT update: no new index entry). "
  "The table is also tiny and churns constantly (24 h retention), so autovacuum_vacuum_scale_factor = 0.02 makes vacuum start early and keep the table small. idem_key is varchar(36) (a UUID) and fingerprint is char(64) (a SHA-256 hex) instead of varchar(200) in V0: smaller rows, more rows per page.")
P("Weak point: I did not isolate the gain of each of these small settings with a separate benchmark. The Q5 timings (0.06 ms) show the lookup/update are fast, but I cannot honestly say how much of that is fillfactor versus the primary key. A HOT-update count was reported during review, but its raw counter output is not included with the benchmark artifacts, so I do not use it as verified evidence here. The primary key is the big win; the other settings are plausible maintenance improvements that still need isolated measurement.", italic=True)
H("3.4 What I tried and could not do", 2)
BL(["Collation experiment (C vs en_US for the key column): the sandbox has no en_US locale, so I skipped it. Keys are random ASCII, so the C/'binary' ordering is the right choice anyway.",
    "Compression (lz4 TOAST): skipped for lack of time. Bodies over 2 KB are already TOASTed (compressed with pglz) by default."])
H("3.5 Index alternatives considered", 2)
T(["Index option", "Potential fit", "Decision / limitation"], [
    ["Partial expiry index", "Could reduce index size if it covered only rows needing cleanup.", "A moving predicate such as expires_at <= now() cannot define an index predicate because now() is not immutable. No stable selective predicate was identified; not benchmarked."],
    ["Covering lookup index", "Could avoid heap access for metadata-only reads.", "The GET returns content, so INCLUDE(content) would make a large index and still risks TOAST/visibility-map heap access. The point lookup already reads only 2-4 buffers; not justified at this scale."],
    ["BRIN on expires_at", "Compact expiry index if physical row order correlates with expiration time.", "The workload mixes TTLs and inserts, so that correlation was not established. BRIN may return many false-positive heap pages; not benchmarked."],
], [3.3, 4.1, 9.2])

H("4. Benchmark: V0 vs V1")
rows = []
for lab, name in (("v0_nfr", "V0 normal load"), ("v1_nfr", "V1 normal load"), ("v1_peak", "V1 peak load")):
    for op in ("read", "write"):
        if (lab, op) in M:
            r = M[(lab, op)]; rows.append([f"{name} - {op}", f(r["tps"]), f(r["p50_ms"]), f(r["p95_ms"]), f(r["p99_ms"]), f(r["max_ms"])])
T(["Run / operation", "tps achieved", "p50 ms", "p95 ms", "p99 ms", "max ms"], rows, [5.5, 2.2, 2, 2, 2, 2.3])
P("Target was 990 reads/s + 50 writes/s ('normal') and 2,990 + 150 ('peak'). V0 only completed about 1.6 reads/s, so its queue grew for the whole run; its p50 of 28 s is mostly waiting time, which is exactly what a client would experience. V0 was not run at peak load because it already fails at normal load. (The V0 normal-load run was shorter and its first 10 s were not trimmed; this does not matter when every transaction is already delayed by seconds.)")
P("V0 normal-load percentiles have very small samples: 66 completed reads and only 3 writes. The write p95 and p99 therefore equal the largest of three observations, and requests still queued when the run ended are absent from the percentiles. Treat these as evidence of overload, not stable tail estimates.", italic=True)
T(["Max throughput test (closed loop)", "tps", "p95 ms", "p99 ms"],
  [["V0 reads", m("v0_sat_reads", "read", "tps"), m("v0_sat_reads", "read", "p95_ms"), m("v0_sat_reads", "read", "p99_ms")],
   ["V1 reads", m("v1_sat_reads", "read", "tps"), m("v1_sat_reads", "read", "p95_ms"), m("v1_sat_reads", "read", "p99_ms")],
   ["V0 writes (create)", m("v0_sat_writes", "write", "tps"), m("v0_sat_writes", "write", "p95_ms"), m("v0_sat_writes", "write", "p99_ms")],
   ["V1 writes (create)", m("v1_sat_writes", "write", "tps"), m("v1_sat_writes", "write", "p95_ms"), m("v1_sat_writes", "write", "p99_ms")]], [6, 3, 3, 3])
P("Why writes improved too (32 -> 3,517 per second): the create path first checks the idempotency key. Without an index on idem_key that check is a sequential scan of 500,000 rows, so every write paid for a scan.")
P("Weak point: V1 shows two max-latency values near 1 s (922 ms read, 984 ms write) at normal load. I did not investigate their cause (single outliers; p99 is unaffected), but max latency is not a number to rely on.", italic=True)

H("5. Partitioning")
P("Idea: snippets have a TTL, so range-partition by expires_at. Cleanup then becomes DROP PARTITION instead of DELETE. I built two versions with identical data: P31 (daily partitions, 37 of them) and P6 (weekly, 6 of them).")
IMG("partitions.png", 13)
T(["Variant", "Read p99 normal ms", "Max reads/s", "Write p99 normal ms", "Read p99 at peak ms", "Peak write p99 ms"],
  [[n, m(f"{l}_nfr", "read", "p99_ms"), m(f"{l}_sat_reads", "read", "tps"), m(f"{l}_nfr", "write", "p99_ms"), m(f"{l}_peak", "read", "p99_ms"), m(f"{l}_peak", "write", "p99_ms")]
   for l, n in (("v1", "V1 not partitioned"), ("h16", "H16 hash, 16 partitions"), ("p6", "P6 weekly"), ("p31", "P31 daily"))], [4, 2.5, 2.2, 2.6, 2.6, 2.4])
P("H16 (hash partitioning, added after review) is explained in 5.1. Note that V1, P6 and P31 were measured on the same 2.3M-row data; H16 was measured later on the data that remained after the cleanup tests (about 1.5M rows), side by side with a repeat of V1 (section 5.2).", italic=True)
P("The result is the opposite of what the textbook slide suggests, and I think it is the most useful finding of this SIS:")
BL(["A GET only knows paste_key, not the expiry time. The partition key is expires_at, so PostgreSQL cannot choose a partition and must probe all of them. EXPLAIN for P31 shows an Append node over 34 partitions (3 of the 37 are pruned by 'expires_at > now()'), 31 of them index scans, plus 11 ms of planning time. V1 does one index scan.",
    "Result: daily partitioning made reads about 6x slower at saturation (2,691 vs 16,803 reads/s) and it could not hold the peak load at all (p99 18.6 s, i.e. a growing queue). Weekly partitions (6 probes) were in between (8,712 reads/s) and survived peak load, with p99 about 2x worse than V1.",
    "Primary key problem: PostgreSQL requires the partition column in every unique index, so the key becomes (paste_key, expires_at). The database then no longer guarantees that paste_key is globally unique. To keep the uniqueness rule I added an application-level check (pg_advisory_xact_lock on the key + NOT EXISTS across partitions, see pgbench/write_part.sql). It works, but it is extra code and extra latency on writes (P31 write p99 13.8 ms vs 13.1 ms at normal load, and much worse at saturation: 1,486 vs 3,517 creates/s).",
    "Expired data is only removed when its whole partition has expired: with weekly partitions a 10-minute snippet can sit in the table for up to a week. (Reads still hide it through the expires_at filter.)"])
P("Where partitioning does win is cleanup (next section). The fair conclusion: partitioning by expiry time is worth it for removing data, not for serving reads.")
H("5.1 Hash partitioning (H16): does it fix the read problem?", 2)
P("My first idea was: partition by a hash of paste_key, so a GET goes to exactly one partition and the primary key stays (paste_key), which keeps global uniqueness without the advisory lock. I built it (sql/04_hash_partitioned.sql, 16 partitions) and measured it against V1 on identical data.")
T(["Run", "V1 (repeat) p95 / p99 ms", "H16 p95 / p99 ms"],
  [["1,000 reads/s - read", f"{s('v1b_nfr','read','p95_ms')} / {s('v1b_nfr','read','p99_ms')}", f"{s('h16_nfr','read','p95_ms')} / {s('h16_nfr','read','p99_ms')}"],
   ["50 writes/s - write", f"{s('v1b_nfr','write','p95_ms')} / {s('v1b_nfr','write','p99_ms')}", f"{s('h16_nfr','write','p95_ms')} / {s('h16_nfr','write','p99_ms')}"],
   ["3,000 reads/s - read (peak)", f"{s('v1b_peak','read','p95_ms')} / {s('v1b_peak','read','p99_ms')}", f"{s('h16_peak','read','p95_ms')} / {s('h16_peak','read','p99_ms')}"],
   ["150 writes/s - write (peak)", f"{s('v1b_peak','write','p95_ms')} / {s('v1b_peak','write','p99_ms')}", f"{s('h16_peak','write','p95_ms')} / {s('h16_peak','write','p99_ms')}"],
   ["max reads/s", s('v1b_sat_reads','read','tps'), s('h16_sat_reads','read','tps')],
   ["max creates/s", s('v1b_sat_writes','write','tps'), s('h16_sat_writes','write','tps')]], [6, 5.5, 5.5])
P("Result: it is better than daily range partitioning (no advisory lock, 8,881 reads/s against 2,691), but it is still about 2x slower than not partitioning at all (8,881 vs 17,479 reads/s), and at peak load the read p99 is 13 ms instead of 1.2 ms. The likely reason (I did not profile it) is that even though only one partition is read, PostgreSQL still does per-partition work (planning/locking all 16) at the start of each statement, and that fixed cost is large when the query itself takes 0.2 ms. "
  "So my earlier suggestion (hash partitioning to keep reads fast) turned out to be only half right: it keeps the correctness advantage, but it does not keep the speed. At this size an unpartitioned table is the best choice for reads.")
H("5.2 How repeatable are the numbers?", 2)
P("V1 was measured twice, hours apart: in the main run and again as 'v1b' next to H16. Normal-load read p99 was 1.21 ms and 0.87 ms; peak read p99 1.23 and 1.17 ms; maximum reads/s 16,803 and 17,479 (4% apart); maximum creates/s 3,517 and 3,117 (11% apart); normal-load write p99 13.1 and 5.4 ms. "
  "So differences of a few percent are noise, write p99 can move by 2x between runs, and the big effects in this report (10x or more) are far outside that noise.")

H("6. Cleanup of expired rows")
P("This test runs 1,000 reads/s for 60 s and starts cleanup at second 20, leaving 40 seconds of cleanup overlap. Each case got a freshly created backlog of about 1,000,000 expired rows and a vacuumed table. The 5-second percentile windows use the full 60-second run; the cleanup-duration values measure only the cleanup command.")
IMG("cleanup_timeline.png", 14)
rows = []
for lab, name in (("cleanup_v1_big", "One big DELETE (V1)"), ("cleanup_v1_batch", "DELETE in batches of 5,000 (V1)"), ("cleanup_p31_drop", "DROP PARTITION (P31 daily)")):
    r = CL[lab]; rows.append([name, f(r["cleanup_seconds"]) + " s", f(r["wal_mb"]) + " MB", f(r["vacuum_seconds"]) + " s"])
T(["Strategy", "Time to remove 1M rows", "WAL written", "VACUUM needed afterwards"], rows, [6, 3.5, 3, 4])
BL(["One big DELETE: 86 s, 2.3 GB of WAL, and reads fell apart while it ran (worst 5-second p99 of 959 ms, normally 1 ms). The table does not shrink either; the space is only reusable after VACUUM (39 s).",
    "Batched DELETE (5,000 rows per transaction, 20 ms pause): slower overall (106 s) and writes about as much WAL, but once the cleanup was running (from second 20) the read p99 stayed at or below 76 ms in every window and p95 below 6 ms. This is the right way to delete on a non-partitioned table.",
    "DROP PARTITION: 2.1 s, 7 MB of WAL, no VACUUM (0.1 s). The p99 is the 5-8 ms of the daily-partitioned table itself, with one 72 ms window at the moment of the drop (it takes a short lock on the parent table).",
    "A separate micro-test with no other load (results/drop_micro.txt): dropping a 1.1M-row table took 0.58 s and 0 WAL; deleting the same rows took 4.8 s and 1,445 MB of WAL."])
P("Weak points: my first cleanup run was invalid, because leftover autovacuum work from earlier experiments had already slowed reads before the cleanup began. I discarded it (kept in results/first_attempt_contaminated/) and re-ran with identical backlogs, a vacuum, and an idle-autovacuum check. The first 10 s of the batch and daily runs still show start-up noise (p99 721 ms and 121 ms in the first window); the 20-60 s windows are the ones to look at. "
  "The 1M-row backlog is also much larger than what hourly cleanup would see in production, so the big-DELETE numbers are a worst case.", italic=True)

H("7. Connection pooling")
P("PostgreSQL starts one process per connection. Pool size matters in two ways: how many connections the database serves at once, and what it costs to open one. I measured reads against V1, closed loop (each client = one connection).")
IMG("pooling.png", 15)
rows = [[f"{c} direct", s(f"pool_direct_c{c}", "read", "tps"), s(f"pool_direct_c{c}", "read", "p95_ms"), s(f"pool_direct_c{c}", "read", "p99_ms")] for c in (1, 4, 8, 16, 32, 64, 128, 256)]
rows += [[f"{c} via PgBouncer (16 server conns)", s(f"bouncer_c{c}", "read", "tps"), s(f"bouncer_c{c}", "read", "p95_ms"), s(f"bouncer_c{c}", "read", "p99_ms")] for c in (16, 64, 256, 512)]
rows += [["16 new connection per request, direct", s("nopool_direct_c16", "read", "tps"), s("nopool_direct_c16", "read", "p95_ms"), s("nopool_direct_c16", "read", "p99_ms")],
         ["64 new connection per request, direct", s("nopool_direct_c64", "read", "tps"), s("nopool_direct_c64", "read", "p95_ms"), s("nopool_direct_c64", "read", "p99_ms")],
         ["16 new connection per request via PgBouncer", s("nopool_bouncer_c16", "read", "tps"), s("nopool_bouncer_c16", "read", "p95_ms"), s("nopool_bouncer_c16", "read", "p99_ms")],
         ["64 new connection per request via PgBouncer", s("nopool_bouncer_c64", "read", "tps"), s("nopool_bouncer_c64", "read", "p95_ms"), s("nopool_bouncer_c64", "read", "p99_ms")]]
T(["Clients / setup", "reads/s", "p95 ms", "p99 ms"], rows, [8, 3, 3, 3])
BL(["Pool size curve: throughput peaks at about 4-8 connections (20,197 reads/s at 4) and then declines: 14,192 at 64 and 8,576 at 256, while p99 grows from 0.55 ms to 81 ms. More connections do not give more work; they give more processes fighting for 2 CPUs. A good pool size is a small multiple of the CPU count, not hundreds. This is why PostgreSQL pools are small (HikariCP default 10 in SIS #2 is reasonable).",
    "No pool at all (new connection for every request): 213 reads/s and p99 86 ms, versus 17,282 reads/s and 2.5 ms with 16 persistent connections. About 80x slower. Opening a connection costs a process fork plus authentication, more than the query itself.",
    "PgBouncer in transaction mode lets many clients share 16 server connections: with 256 clients it gives 16,862 reads/s and p99 32 ms, versus 8,576 reads/s and 81 ms direct, so 2x the throughput and 2.5x better p99 once there are many clients (e.g. many app instances).",
    "Even for clients that reconnect on every request, PgBouncer lifts 213 -> 4,102 reads/s (20x), because the expensive server connection stays open and only the cheap client-side connection is new.",
    "Honest cost: with only 16 clients PgBouncer is slower than direct connections (12,171 vs 17,282 reads/s, p99 4.3 vs 2.5 ms). It adds a network hop and uses CPU on the same 2 cores. So PgBouncer is for many clients or short-lived connections, not a free speed-up. Prepared statements across transaction pooling need max_prepared_statements (set to 200)."])
P("Recommendation: app-side pool of 10-20 connections per instance (configurable in ServerMain) and PgBouncer when many app instances or short-lived clients need multiplexing. The local SIS3 application changes expose pool waiters and replica-fallback counters for metrics; those changes are present in the companion task workspace but are not in the public upstream main branch as checked for this report.")

H("8. Read replicas")
P("I created an asynchronous streaming replica (pg_basebackup -R), pinned to the second CPU, on the same machine. Reads went to the replica, writes to the primary.")
rr = lambda l: (s(l, "read", "tps"), s(l, "read", "p95_ms"), s(l, "read", "p99_ms"))
T(["Offered read load (reads only)", "One primary: p95 / p99 ms", "Primary + replica (half each): p95 / p99 ms"],
  [[f"{k:,} reads/s", f"{s(f'rep_A_r{k}','read','p95_ms')} / {s(f'rep_A_r{k}','read','p99_ms')}",
    f"primary {s(f'rep_C_primary_r{k}','read','p95_ms')} / {s(f'rep_C_primary_r{k}','read','p99_ms')};  replica {s(f'rep_C_replica_r{k}','read','p95_ms')} / {s(f'rep_C_replica_r{k}','read','p99_ms')}"] for k in (4000, 8000, 12000, 16000)], [4, 5, 8])
P("Up to 8,000 reads/s one primary copes. At 12,000 its p99 is 84 ms and at 16,000 it is overloaded (p99 1.8 s, a growing queue); with a replica taking half of the reads both nodes stay at p99 3-15 ms. So a replica does extend read capacity.")
T(["NFR peak: 3,000 reads/s + 150 writes/s", "Read p95 / p99 ms", "Write p95 / p99 ms"],
  [["One primary does everything", f"{s('rep_mixA_primary','read','p95_ms')} / {s('rep_mixA_primary','read','p99_ms')}", f"{s('rep_mixA_primary','write','p95_ms')} / {s('rep_mixA_primary','write','p99_ms')}"],
   ["Reads on replica, writes on primary", f"{s('rep_mixB_reads','read','p95_ms')} / {s('rep_mixB_reads','read','p99_ms')}", f"{s('rep_mixB_writes','write','p95_ms')} / {s('rep_mixB_writes','write','p99_ms')}"]], [7, 5, 5])
P("At the NFR peak the difference is small (write p99 14.1 -> 6.9 ms, read p99 2.6 -> 2.2 ms): the load is below what one primary can do, so a replica is not needed for speed there. Its value at this load is availability (a standby to fail over to) and headroom for growth, not latency.")
H("8.1 The price: stale reads", 2)
BL(["Replication lag was small: at most 4 ms (replay lag) and 21-115 KB behind under both the normal write load and a write flood of 2,744 creates/s (results/lag_*.csv).",
    "But 'small lag' is not 'no lag'. I tested read-your-writes: insert on the primary, then immediately read the same key from the replica. 98.8% of the reads were stale when issued with no delay and 96.1% at 150 writes/s; the key became visible after 0.6 ms (p50) and 1.8 ms (p99) when idle, 3.5 ms (p99) at 150 writes/s.",
    "For Pastebin this matters: after POST the client immediately opens the new link. So the redirect right after create must read from the primary (or retry on 404 for a few ms). Reads of old snippets can use the replica safely. This is a rule the application has to implement; the database does not do it for you."])
H("8.2 The price: synchronous replication", 2)
P("SIS #1 designed the primary with a synchronous standby (no data loss on failover). I measured what that costs for writes:")
T(["Writes", "Async: p95 / p99 ms", "Sync standby: p95 / p99 ms"],
  [["150 creates/s", f"{s('sync_off_150','write','p95_ms')} / {s('sync_off_150','write','p99_ms')}", f"{s('sync_on_150','write','p95_ms')} / {s('sync_on_150','write','p99_ms')}"],
   ["max (closed loop)", f"{s('sync_off_sat','write','tps')} tps; {s('sync_off_sat','write','p95_ms')} / {s('sync_off_sat','write','p99_ms')}", f"{s('sync_on_sat','write','tps')} tps; {s('sync_on_sat','write','p95_ms')} / {s('sync_on_sat','write','p99_ms')}"]], [4, 6, 7])
P("Synchronous standby cut maximum write throughput from 2,532 to 783 per second (3.2x), and at 150 writes/s the p99 went from 10 ms to 1.2 s. The p50 hardly moved (2.1 ms), so the median hides the problem; the tail is where the cost is. "
  "Weak point: the standby is on the same machine and shares one disk with the primary, so every commit waits for a second fsync on the same device. A standby on another host (or in another availability zone) would add network round-trip instead, and the exact numbers would differ. Treat this as 'synchronous replication has a real tail-latency cost', not as a prediction of production values.", italic=False)

H("9. Recommendation and what I would ship")
BL(["Schema V1: primary key = paste_key, expires_at index, idempotency table with fillfactor 85 and low autovacuum/analyze thresholds. The local SIS3 branch adds these storage settings in Flyway V5.",
    "Cleanup: the local SIS3 application uses bounded DELETE batches (5,000 rows) and removes blob references in bounded batches. Do not run one huge DELETE.",
    "Partitioning: not now. At 2M rows the read penalty (6x for daily) outweighs the cleanup win. Revisit when the table is so large that batched DELETE and VACUUM cannot keep up (hundreds of millions of rows); then choose weekly partitions and accept the application-level uniqueness check. Hash partitioning keeps uniqueness but still halves read throughput (5.1), so it is only worth it for reasons other than speed (for example spreading a table too large for one disk).",
    "Pooling: app-side pool of about 10-20 per instance; PgBouncer (transaction mode) when there are many instances.",
    "Replica: one async replica for failover and for reads of old snippets; reads right after a create go to the primary. Use synchronous replication only if zero data loss is required, and measure its tail latency on the real topology."])

H("10. Limits of this work (read this before trusting the numbers)")
BL(["2 CPUs and 8 GB RAM for everything. pgbench shares the CPUs with PostgreSQL, so absolute throughput is lower than on a dedicated server. Ratios between variants are more trustworthy than raw numbers.",
    "2,000,000 snippets, not the 10 million in the SIS #1 estimate. Everything fits in the cache after warm-up, so these results show CPU and lock behaviour, not disk-bound behaviour. With a larger-than-RAM table, the V0 vs V1 gap would be even larger.",
    "The replica is on the same machine and the same disk. Replica scale-out and synchronous replication numbers are indicative only. No network latency is included.",
    "Mostly single runs (V1 was repeated once, section 5.2; no confidence intervals). Differences of a few percent should not be trusted; differences of 2x or more were consistent across the normal, peak and saturation runs, so I treat those as strong directional evidence, not a statistical confidence interval.",
    "lz4 compression and a collation test were not benchmarked. Weekly P6 was not re-measured in the controlled cleanup test (only the daily variant), because it works the same way and differs only in how long expired data is retained.",
    "TLS and authentication are off in the test (PgBouncer in trust mode). This is a benchmark environment, not a security setup.",
    "The first cleanup attempt was invalid and was replaced by the controlled re-run (the reported numbers). The sandbox restarted during the work; the database was recovered from disk and the cache re-warmed before each affected run."])

H("11. How to reproduce")
P("The companion task directory contains scripts in sis3/scripts, SQL in sis3/sql, pgbench scripts in sis3/pgbench, and summary results in sis3/results. Raw per-transaction logs are excluded. Order: setup_primary.sh -> gen_text_pool.py -> sql/01..03 -> run_explain.sh -> run_main.sh -> run_cleanup_all.sh -> run_cleanup_p31.sh -> run_pool.sh -> run_replica.sh -> run_hash.sh -> make_charts.py -> make_report.py. Run scripts with 'bash script.sh'. See sis3/README.md for diagrams and details.")
OUT = os.path.join(B, "SIS3_Report.docx")
doc.save(OUT); print(f"saved {OUT}")
