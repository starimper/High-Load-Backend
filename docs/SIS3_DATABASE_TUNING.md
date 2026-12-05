# SIS #3 — Database tuning

## Workload and target

The service is read-heavy: about 1,000 reads/s and 50 writes/s at average load,
with point reads by the random eight-character `paste_key`, expiry checks on
every read, and hourly cleanup of expired rows. Large bodies are stored outside
PostgreSQL; PostgreSQL is therefore a metadata and small-content store.

## Changes applied

| Change | Why it helps | Trade-off |
|---|---|---|
| `snippets` is HASH partitioned into 16 partitions | Equality on `paste_key` prunes to one partition, reducing index/tree and buffer contention | More relations and maintenance work; the modulus must be planned before a future repartition |
| `(paste_key, expires_at) INCLUDE (created_at, blob_id, size_bytes)` | The normal GET has one composite lookup; the body remains in the heap/TOAST instead of making the index exceed the 8 KB page limit | Larger indexes and extra write cost; content fetch is still required for small bodies |
| `expires_at` index on every partition | Cleanup finds the next expired batch without scanning live rows | Expiry deletes still generate WAL and bloat; cleanup remains batched |
| Hikari write pool plus optional read pool | Bounds connections, reuses sessions, and sends GETs to replicas | Read replicas are eventually consistent; read-after-write needs stickiness |
| `sis3_explain.sql` | Captures plans for lookup hits/misses, expired rows, idempotency, cleanup, counters, inserts, and updates | EXPLAIN ANALYZE executes writes and aggregate scans; run only against a disposable or staging copy |

The migrations are `V3__partition_and_index_snippets.sql` and
`V4__remove_redundant_partition_indexes.sql`. V3 takes an `ACCESS EXCLUSIVE`
lock on the source table before the rename/copy and validates source and target
row counts. This makes the cutover safe against concurrent writes, but it still
requires an operator-approved migration window because the lock blocks writes.
V4 removes the redundant inherited primary-key indexes; the per-partition unique
`paste_key` indexes are the actual point-read constraint. V3 keeps the old table
as `snippets_legacy` until `db/sis3_validate_cutover.sql` passes. Drop it only
after a backup and validation; do not drop it during an application deploy.
If an earlier release has already recorded V3 in Flyway, do not edit that
released migration in place: ship the locking/validation change as a new
versioned migration and verify the checksum during deployment.

## Replica and pool configuration

Use `--postgres-url` for the primary and optionally
`--postgres-read-url` for a streaming read replica. Writes, idempotency records,
cleanup, and migrations always use the primary. GETs and read-only counters use
the read pool. If a replica returns NOT_FOUND or is unavailable immediately
after a write, the service retries the primary so read-after-write behavior
remains correct. If no read URL is provided, the read pool is the primary pool.

The default pool is 10 connections and is configurable with
`--postgres-pool-size` and `--postgres-read-pool-size`. Size it from database
capacity, not HTTP thread count: `pool_size <= (postgres max_connections - admin
reserve) / app instances`. Pool acquisition waiters and replica fallbacks are
available through `PostgresPasteService.poolSnapshot()` and
`replicaFallbacks()` for application metrics. Pooling avoids one
TCP/authentication/session setup per request; it does not make the database
faster by itself.

## Before / after evidence

`results/postgres-mixed-repeated/run-01..run-05/mixed.csv` is historical evidence.
The controlled before/after run is in `results/sis3-benchmark.csv`, with five
runs per phase and median values. The benchmark
is local, eight client workers, 80% 1 KB GET, 15% 64 KB GET, and 5% 1 KB POST;
it is a comparative engineering result, not a production capacity claim.

The CSV records requests/s, p50, p95, p99, and errors. The observed end-to-end
result is mixed rather than a claimed win; plan-level gains and their limits are
explained in `results/sis3-explain.md`. Network protocol and application code
were held constant.

## Operational checks

1. Run `db/sis3_explain.sql` on a staging copy and confirm `Partition Pruning`
   for the point lookup and an index scan for cleanup.
2. Compare `SELECT count(*)` on `snippets` and `snippets_legacy`; validate a
   sample of keys and blob references.
3. Monitor `pg_stat_user_tables`, `pg_stat_user_indexes`, replica lag, pool
   acquisition time, replica fallback count, and p95/p99. Keep the legacy table
   until these checks pass.
4. Cleanup uses bounded batches (`--postgres-cleanup-batch-size`, default 5,000)
   so expired rows do not create one unbounded transaction or memory spike. If
   time-based partitioning is adopted later, replace the batch delete with an
   operator-controlled partition drop.

The SIS3 migrations and application changes are in the local companion task
workspace. The upstream GitHub `main` branch still contains only the original
Flyway V1 and the single-statement cleanup implementation as checked on
2026-11-28; publish the corresponding project changes before using the report
as evidence of upstream repository contents.
