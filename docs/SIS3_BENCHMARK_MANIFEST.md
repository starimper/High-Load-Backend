# SIS3 benchmark manifest

The database-only and application-level measurements are separate experiments.
They must not be presented as one before/after number.

## Database-only experiment

- Workload: PostgreSQL `pgbench`, point GETs, creates, cleanup, pooling, and replica tests.
- Host: 2 CPUs / 8 GB RAM; load generator shares the host with PostgreSQL.
- Database versions: PostgreSQL 16 for `sis3/`; PostgreSQL 18.6 for the application EXPLAIN rerun.
- Data: 2,000,000 live snippets plus expired backlog and 500,000 idempotency rows in the original lab; the application rerun contains approximately 395,792 rows.
- Warm-up: cache warm-up before measurement; main schema tests lasted 90 seconds at normal/peak load and 45 seconds at saturation, with the first 10 seconds trimmed (80 and 35 seconds retained). V0 normal load lasted 40 seconds and was not trimmed. Cleanup reads were monitored for 60 seconds, with cleanup starting at second 20; percentile windows use the full minute.
- Reported statistics: per-transaction p50/p95/p99, throughput, errors, and selected replication lag.
- Under open-loop `pgbench -R`, transaction latency in the per-transaction log includes schedule lag; `lag_p99_ms` reports that component's p99 separately. The p95/p99 figures are not execution-only latency.
- Limitation: the replica shares the host and disk with the primary, so replica and synchronous-standby numbers are directional rather than production capacity claims.

## Application before/after experiment

- Workload: 80% GET 1 KB, 15% GET 64 KB, 5% POST 1 KB.
- Protocols: REST and gRPC over the same service implementation.
- Repetitions: five runs per phase; the CSV contains medians.
- Before: single-table `snippets_legacy`.
- After: V3 hash partitions plus V4 removal of redundant parent indexes.
- Result: REST throughput was effectively unchanged and gRPC throughput declined. The correct conclusion is that hash partitioning did not provide an end-to-end win at this data size.

## Reproducibility requirements

Every future rerun should record the PostgreSQL version, row counts, schema name, migration versions, pool sizes, client count, offered rate, duration, cache state, CPU topology, and whether the run was direct or through PgBouncer. Do not compare runs with different row counts as a single before/after result.
