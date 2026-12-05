# SIS #4 — scale-out and resilience

This folder contains the application container, Kubernetes manifests, local PostgreSQL/Redis/Kafka dependencies, an open-loop k6 profile, and the measured load report. The service supports bounded local cache-aside plus optional shared Redis positive/negative entries, bounded request queues, overload responses, request limits, retry/idempotency support, health routes, and PostgreSQL persistence. When `KAFKA_BOOTSTRAP_SERVERS` is set, successful non-replayed creates enqueue a `paste.created` event asynchronously. A background consumer group processes the events for analytics counts and commits offsets after processing. Kafka is best-effort and PostgreSQL remains authoritative; without an outbox, a process crash can lose an event.

## Start the local stack

Prerequisites: Docker Desktop with Linux containers and Kubernetes enabled, kubectl, and Metrics Server. In the project root:

```powershell
docker compose -f sis4/dependencies.compose.yaml up -d
docker build -t pastebin-sis4:sis4-v3 .
kubectl apply -f sis4/k8s.yaml
kubectl rollout status deployment/pastebin -n pastebin
kubectl get hpa,pods,svc -n pastebin
kubectl top pods -n pastebin
```

The Kubernetes config uses Compose-published dependency ports via `host.docker.internal`. It includes a demo-only database password matching the Compose file; change both before any shared or public deployment. HPA requires Metrics Server. The Docker Desktop test cluster used for the checked-in results has one node. The Service is NodePort 30080; this host did not expose that port to Windows localhost.

## Run the load profile

The checked-in `k6-run.yaml` mounts `load.js` from a ConfigMap and runs k6 inside the cluster against `http://pastebin.pastebin.svc.cluster.local`. Create/update its ConfigMap and run it from the project root:

```powershell
kubectl create configmap sis4-k6-script -n pastebin --from-file=load.js=sis4/load.js --dry-run=client -o yaml | kubectl apply -f -
kubectl delete pod sis4-k6 -n pastebin --ignore-not-found
kubectl apply -f sis4/k6-run.yaml
kubectl logs -f -n pastebin sis4-k6
```

The load script seeds 100 small snippets, then sends an open-loop ramp from 50 to 1,000 iterations/s with a 95% read / 5% create mix. It checks error rate below 1%, p95 below 100 ms, and p99 below 150 ms. The completed run output and measurements are in [`BOTTLENECK_ANALYSIS.md`](BOTTLENECK_ANALYSIS.md) and [`results/`](results/).

For the current local-blob adapter, keep test content below 64 KB because large blobs are stored on each pod's local filesystem. Use shared object storage before serving large blobs from multiple replicas. The source's REST listener binds to `0.0.0.0` in the container; `-Dpastebin.bind` can override this.
