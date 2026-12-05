# SIS #3 EXPLAIN ANALYZE evidence

Database: PostgreSQL 18.6, local Windows host, 395,792 rows copied by V3.
V4 removes the redundant inherited `(paste_key, created_at)` primary-key indexes
after validating that every partition already has a unique `paste_key` index.
The full reproducible SQL is `src/main/resources/db/sis3_explain.sql`.

## Point lookup

Before, on `snippets_legacy`:

```text
Index Scan using snippets_expires_idx on public.snippets_legacy
  Index Cond: (expires_at > now())
  Filter: (paste_key = 'A0eJdHc6')
  Buffers: shared hit=3
  Planning Time: 4.433 ms  Execution Time: 0.087 ms
```

After, on partitioned `snippets`:

```text
Index Scan using snippets_p0_key_uq on public.snippets_p0
  Index Cond: (paste_key = 'A0eJdHc6')
  Filter: (expires_at > now())
  Rows Removed by Filter: 1
  Buffers: shared hit=1 read=2
  Planning Time: 2.131 ms  Execution Time: 0.056 ms
```

The old plan used the expiry index then filtered by key. The new plan pruned to
one hash partition and used the partition-local unique key index. The warm-query
latency is effectively equal at this dataset size, so no single-query p95 gain
is claimed.

## Expiry cleanup

After V3 the cleanup query uses `Merge Append` over the 16 partitions and an
`Index Scan` on each child’s `expires_at` index. It returned 1,000 rows in
3.243 ms with 350 shared buffers touched. This avoids a heap scan of all live
rows. Partitioning by `paste_key` does not prune cleanup, which is the trade-off
for optimizing the dominant point-read path.

## End-to-end interpretation

The exact five-run medians are in `sis3-benchmark.csv`. REST changed from
13,441 to 13,323 requests/s (-0.9%), p95 from 1.594 to 1.525 ms (-4.3%), and
p99 from 2.560 to 2.175 ms (-15.0%). gRPC changed from 10,859 to 8,435
requests/s; p95 and p99 changed from 1.674/2.809 ms to 1.593/2.839 ms. All
runs had zero errors. These final-V4 measurements include protocol,
JVM, client scheduling, and local blob effects, so no throughput win is claimed.

The defensible gains are structural: point reads use one partition-local key
index, cleanup uses expiry indexes instead of a broad scan, and pooled read
connections can be sent to a replica with `--postgres-read-url`. A production
decision should repeat this with a real primary/replica pair, a larger active
dataset, and `pg_stat_statements` plus pool-wait metrics.
