# SIS #4 bottleneck analysis

## Result

The local Docker Desktop run completed the configured open-loop profile through the Kubernetes Service DNS name. It scheduled 145,499 iterations (145,599 HTTP requests including 100 setup creates) across 5m30s, ramping from 50 to 1,000 iterations/s and back down. k6 reported zero failed requests, p95 6.23 ms, p99 10.09 ms, median 0.433 ms, average 1.23 ms, and maximum 1.13 s. All three configured k6 thresholds passed: error rate below 1%, p95 below 100 ms, and p99 below 150 ms. The long maximum is an outlier despite the good percentiles.

The profile establishes that this local stack served the scheduled arrival-rate profile without k6 dropping iterations or HTTP errors. The aggregate output does not include stage-tagged percentiles, so per-stage p95 values cannot be reported honestly. Do not interpret this as a production capacity guarantee: the app, load generator, and dependencies ran on one Docker Desktop Kubernetes node on one workstation.

## Scale and dependencies observed

- Kubernetes: Docker Desktop Kubernetes v1.36.1; one node (`desktop-control-plane`). Metrics Server was Ready and `kubectl top` returned node/pod CPU and memory. HPA events showed it scale from 2 to 3 and then 4 replicas during the ramp. It later scaled down to 3; at the final sample, pods used 4m CPU each against 250m requests, with 156–167 MiB memory each. HPA target was 65%, range 2–8.
- App: all three remaining replicas were Ready after the run. Per-pod `/metrics` checks returned zero errors, rate limits, Kafka publish failures, and Kafka consumer failures. These process counters are cumulative across earlier smoke/load activity and are not used as test-only totals. The service had three ready endpoints; service-level traffic can be uneven because connection reuse and kube-proxy distribute connections, not individual HTTP requests.
- PostgreSQL: Compose PostgreSQL 16 reported 14,514 snippet rows and 7 open sessions immediately after the run (1 active). The active-session count is a point-in-time sample; DB CPU and per-stage query latency were not recorded.
- Kafka: Compose Kafka 3.7.1 had 14,514 offsets in `paste-events` partition 0. The sum of `kafka_events_processed` across the current app pods was also 14,514, with zero consumer/publish failures. This is a cumulative end-state consistency check, not a run-only event count.
- Redis: Compose Redis 7.4 was reachable. Its cumulative `INFO stats` showed 301 keyspace hits and 202 misses, with no evictions or command errors. App-local caches absorb most repeated reads, so Redis hit rate alone is not the overall cache hit rate.
- Runtime image: `pastebin-sis4:sis4-v3`, image ID `sha256:16824aa9b32cb878d583d79d216b146675a45d717922ebee5c8659f4e95c7c20`.

## Bottleneck conclusion

No service bottleneck was reached in this run: the scheduled ramp up to 1,000 iterations/s passed its k6 thresholds, and HPA added replicas as CPU crossed its target. The local test does not identify a saturation point. The 1.13 s maximum request indicates a rare tail outlier worth investigating in a longer, repeated run with tracing or per-stage histograms, but it did not move p99 beyond 10.09 ms.

PostgreSQL remains the most likely shared scaling constraint for heavier write mixes because all replicas use one primary; this run did not measure database CPU or latency by stage, so that remains a hypothesis rather than a measured bottleneck. CPU-based HPA also cannot react directly to DB wait. Local blob files remain pod-local, so content above the 64 KB external-blob threshold needs shared storage before replicas can safely serve it. Kafka is best-effort analytics without a transactional outbox; it must not be used as authoritative business state.

## Test definition and evidence

- 100 seeded small snippets; 95% reads and 5% creates.
- Arrival-rate stages: 50→100 iterations/s over 1 minute, 100→500 over 2 minutes, 500→1,000 over 2 minutes, then 1,000→0 over 30 seconds.
- HPA: 2–8 replicas at 65% requested CPU. PostgreSQL pool is 2 per pod, up to 16 at 8 replicas.
- k6 image: `grafana/k6@sha256:3d8e5c7f1d53ec59408c2ffbd9943602a0985ffcbd4a2430ec00f3ffca89796e`.
- Full k6 output: [`results/k6-run.log`](results/k6-run.log). HPA sample, pod resource sample, and Kubernetes events are preserved in [`results/`](results/).

Docker Desktop did not expose NodePort 30080 to the Windows host, so the valid test ran as a short-lived in-cluster k6 pod and targeted `http://pastebin.pastebin.svc.cluster.local`. This bypassed the host-port limitation while still using the Kubernetes Service and its ready pod endpoints. For a multi-node/production assessment, repeat from an external load generator through the intended ingress and collect DB CPU/query latency and stage-tagged k6 metrics.
