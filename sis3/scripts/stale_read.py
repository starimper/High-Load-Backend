"""Read-your-writes test: insert on the primary, read the same key at once from the replica.
Prints: stale share (key not visible right after the insert) and time until the key becomes visible on the replica."""
import sys, time, random, string, csv, os, statistics
import psycopg

schema, label = sys.argv[1], sys.argv[2]
N = int(sys.argv[3]) if len(sys.argv) > 3 else 3000
opts = f"-c search_path={schema},public"
pri = psycopg.connect("host=127.0.0.1 port=5433 dbname=pastebin user=postgres", autocommit=True, options=opts)
rep = psycopg.connect("host=127.0.0.1 port=5434 dbname=pastebin user=postgres", autocommit=True, options=opts)
alpha = string.ascii_letters + string.digits
stale, visible_ms = 0, []
for i in range(N):
    key = "S" + "".join(random.choices(alpha, k=7))
    pri.execute("INSERT INTO snippets (paste_key, created_at, expires_at, content) VALUES (%s, now(), now() + interval '1 day', 'x') ON CONFLICT DO NOTHING", (key,))
    t0 = time.perf_counter()
    found = rep.execute("SELECT 1 FROM snippets WHERE paste_key = %s", (key,)).fetchone()
    if not found:
        stale += 1
        while not rep.execute("SELECT 1 FROM snippets WHERE paste_key = %s", (key,)).fetchone():
            if time.perf_counter() - t0 > 5: break
        visible_ms.append((time.perf_counter() - t0) * 1000)
    time.sleep(0.002)
visible_ms.sort()
def q(p): return round(visible_ms[min(len(visible_ms) - 1, int(p * len(visible_ms)))], 2) if visible_ms else 0
path = "/mnt/user-data/outputs/sis3/results/stale_reads.csv"; new = not os.path.exists(path)
row = dict(label=label, inserts=N, stale_reads=stale, stale_pct=round(100 * stale / N, 2), visible_p50_ms=q(.5), visible_p99_ms=q(.99), visible_max_ms=q(1.0) if visible_ms else 0)
w = csv.DictWriter(open(path, "a", newline=""), fieldnames=list(row))
if new: w.writeheader()
w.writerow(row); print(row)
