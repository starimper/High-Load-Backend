# SIS #3: Database tuning (Pastebin storage layer)

Everything in this folder was run on a real PostgreSQL 16 + PgBouncer 1.22 + pgbench 16 in a 2-CPU / 8 GB sandbox.
The full explanation of every gain, with tables and charts, is in **SIS3_Report.docx**. This README is the map.

## What was done

| Topic | What I did | Where |
|---|---|---|
| Schema + indexes | V0 naive schema vs V1 tuned (PK = paste key, `expires_at` index, idempotency table fillfactor 85) | `sql/01_baseline_v0.sql`, `sql/02_tuned_v1.sql` |
| Query plans | `EXPLAIN (ANALYZE, BUFFERS)` for 7 queries on 4 schemas | `sql/explain.sql`, `results/explain/*.txt` |
| Partitioning | Range by `expires_at`, daily (P31) and weekly (P6); cleanup by DROP PARTITION | `sql/03_partitioned.sql`, `sql/cleanup_partitions.sql` |
| Hash partitioning | 16 hash partitions on paste_key: keeps global uniqueness, but reads are still ~2x slower than unpartitioned | `sql/04_hash_partitioned.sql`, `scripts/run_hash.sh` |
| Cleanup strategies | big DELETE vs batched DELETE vs DROP PARTITION under 1,000 reads/s | `scripts/run_cleanup_all.sh`, `results/cleanup*.csv` |
| Connection pooling | pool-size curve, no pool, PgBouncer | `scripts/run_pool.sh`, `scripts/pgbouncer.ini` |
| Read replica | async streaming replica, lag, stale reads, synchronous standby cost | `scripts/run_replica.sh`, `scripts/stale_read.py` |
| Benchmark | open-loop pgbench, p50/p95/p99 from per-transaction logs, first 10 s trimmed | `scripts/run_pgbench.sh`, `scripts/analyze.py`, `results/summary*.csv` |

## Architecture used in the experiment

```mermaid
flowchart LR
  subgraph Clients
    A[App / pgbench clients]
  end
  A -->|writes + reads right after create| PGB[PgBouncer<br/>transaction pooling<br/>16 server connections]
  A -->|reads of older snippets| REPL
  PGB --> PRI[(Primary<br/>PostgreSQL 16<br/>CPU 0, port 5433)]
  PRI -- async WAL streaming --> REPL[(Replica<br/>CPU 1, port 5434)]
  PRI -. optional sync standby<br/>(measured: 3x lower write throughput) .-> REPL
```

## Schema (V1, recommended)

```mermaid
erDiagram
  SNIPPETS {
    varchar8 paste_key PK "lookup key, random 8 chars"
    timestamptz created_at
    timestamptz expires_at "indexed, used by cleanup"
    text content "TOASTed when large"
  }
  IDEMPOTENCY_KEYS {
    varchar36 idem_key PK "client Idempotency-Key (UUID)"
    char64 fingerprint "SHA-256 of the request"
    varchar8 paste_key "filled after create"
    timestamptz created_at "indexed, 24 h retention"
  }
  IDEMPOTENCY_KEYS }o--o| SNIPPETS : "points to"
```

## Request paths

```mermaid
sequenceDiagram
  participant C as Client
  participant B as PgBouncer
  participant P as Primary
  participant R as Replica
  C->>B: POST /pastes (Idempotency-Key)
  B->>P: INSERT idem ON CONFLICT DO NOTHING
  B->>P: INSERT snippet ON CONFLICT DO NOTHING
  B->>P: UPDATE idem SET paste_key
  P-->>R: WAL (async, ~1-4 ms behind)
  C->>B: GET /{key} right after create
  B->>P: SELECT ... WHERE paste_key=$1 AND expires_at>now()
  Note over C,R: 96-99% of immediate reads from the replica were stale, so read-after-create goes to the primary
  C->>R: GET /{key} (older snippet)
  R-->>C: one index scan, ~0.2 ms
```

## Partition layout (why daily partitions hurt reads)

```mermaid
flowchart TB
  Q["GET key=abc12345<br/>(expiry time unknown)"] --> PP[snippets partitioned by expires_at]
  PP --> D1[day 1] & D2[day 2] & D3[day 3] & Dn["... 34 partitions probed"]
  CL[cleanup job] -->|DROP TABLE, 2 s, 7 MB WAL| OLD[fully expired partition]
```

## Headline results (details and caveats in the report)

| | V0 | V1 |
|---|---|---|
| Max reads/s | 1.6 | 16,803 |
| Read p95 / p99 at 1,000 reads/s | 44,658 / 44,813 ms (overloaded) | 0.61 / 1.21 ms |
| Write p95 / p99 at 50 writes/s | 33,942 / 33,942 ms (overloaded) | 2.5 / 13.1 ms |

* Daily partitioning made reads ~6x slower (every GET probes all partitions) but made cleanup 40x faster (2 s vs 86 s, 7 MB vs 2.3 GB WAL).
* Hash partitioning (16 partitions) keeps uniqueness and is better than daily range (8,881 vs 2,691 reads/s) but still ~2x slower than no partitioning (17,479). V1 measured twice: reads/s within 4%, creates/s within 11%.
* Pooling: no pool = 213 reads/s; 16 pooled connections = 17,282/s. PgBouncer helps only with many clients (256 clients: 16,862 vs 8,576 reads/s direct) and is slower with few.
* Replica: handles 16,000 reads/s when one primary is overloaded; but reads right after a write are stale 96-99% of the time.
* Synchronous standby: max writes 2,532 -> 783/s, p99 at 150 writes/s 10 ms -> 1.2 s (standby on the same disk, so indicative only).

## Limits (honest list)

2 CPUs shared with the load generator; 2M rows not 10M; replica on the same machine; run durations vary by experiment (90 s normal/peak, 45 s saturation, 60 s cleanup monitoring); lz4 and collation not measured; only V1 was repeated (once); the first cleanup attempt was invalid (autovacuum noise) and is kept in `results/first_attempt_contaminated/`; raw per-transaction logs (~500 MB) are not included, only the CSV summaries. V0 normal-load percentiles use 66 reads and 3 writes, so those tail estimates are not statistically stable.

## Reproduce

Run with `bash script.sh` (not `./script.sh`). Order: `scripts/setup_primary.sh`, `scripts/gen_text_pool.py`, `sql/00..03`, `scripts/run_explain.sh`, `scripts/run_main.sh`, `scripts/run_cleanup_all.sh`, `scripts/run_cleanup_p31.sh`, `scripts/run_pool.sh`, `scripts/run_replica.sh`, `scripts/run_hash.sh`, `scripts/make_charts.py`, `scripts/make_report.py`.
Needs PostgreSQL 16, PgBouncer, python3 (psycopg, matplotlib, python-docx).

## Production migration notes

* V1 matches the upstream Flyway V1 migration (PK on `paste_key`, `snippets_expires_idx`, `idem_created_idx`). The local SIS3 work adds Flyway V2-V5; these additions are in this task workspace and are not in upstream `main` as checked on 2026-11-28.
* The application cleanup path now deletes expired rows in bounded batches of 5,000 and removes blobs incrementally. Never replace it with one unbounded DELETE.
* The optional hash-partition migration takes an exclusive source-table lock during copy and validates row counts. Run `db/sis3_validate_cutover.sql` before removing `snippets_legacy`.
