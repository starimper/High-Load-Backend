# REST Pastebin

This project is a browser-friendly Pastebin service built around a REST/JSON API. Users can create text snippets, assign a time-to-live (TTL), and open the resulting local link in a browser.

The current application is REST-first. It starts the Netty REST server by default and uses one shared business service for validation, idempotency, expiration, and persistence. A separate gRPC adapter remains in the repository only as a comparison model for the protocol benchmark; it is not part of the normal browser deployment.

## 1. Current REST architecture

```mermaid
flowchart LR
    B["Browser or REST client"] --> H["Netty REST server\nHTTP/1.1 + JSON\n127.0.0.1:8080"]
    H --> V["Request validation\n1 MiB limit\nTTL validation"]
    V --> I["Idempotency-Key\nreplay protection"]
    I --> W["WriteService\ncreate + idempotency"]
    H --> C["Bounded cache-aside\nlocal + optional Redis"]
    C --> R["ReadService\nread + expiry checks"]
    W --> S["Shared persistence rules"]
    R --> S
    S --> D["PostgreSQL adapter"]
    D --> F["Local blob directory\ncontent over 64 KB"]
    H --> O["Health, readiness\nand metrics"]
    W -. optional async event .-> K["Kafka\npaste.created"]
```

The request path is deliberately simple:

1. The browser sends JSON to the REST server.
2. The server validates the JSON, TTL, body size, and optional idempotency key.
3. `WriteService` creates a random eight-character key and enforces idempotency rules.
4. `ReadService` checks expiration and reads through the bounded cache before PostgreSQL.
5. Both application services share the PostgreSQL adapter in the current single-process deployment.
6. Flyway creates the schema and HikariCP manages the JDBC pool.
7. PostgreSQL stores content up to 64 KB in the row. Larger content is stored in the configured local blob directory and referenced by UUID.

The local blob directory is a teaching/demo substitute for the S3 object storage described in SIS #1. Redis is an optional shared read cache configured with `REDIS_HOST` and `REDIS_PORT`; each pod retains a bounded local cache as its first level. When `KAFKA_BOOTSTRAP_SERVERS` is configured, successful non-replayed creates publish an asynchronous `paste.created` event for a background analytics consumer. Delivery is best effort and does not replace PostgreSQL as the source of truth. S3, an API gateway, authentication, and multi-AZ deployment are not implemented here.

## 2. Browser workflow

```mermaid
sequenceDiagram
    participant U as Browser
    participant A as REST server
    participant W as WriteService
    participant Q as ReadService
    participant DB as Storage adapter

    U->>A: GET /
    A-->>U: HTML form
    U->>A: POST /v1/pastes + Idempotency-Key
    A->>W: validate and create
    W->>DB: save snippet and idempotency record
    DB-->>W: key and expiration
    W-->>A: creation result
    A-->>U: local link /p/{key}
    U->>A: GET /p/{key}
    A->>Q: read and check expiration
    Q->>DB: read snippet if not cached
    DB-->>Q: content
    Q-->>A: snippet
    A-->>U: rendered text
```

The browser uses the same idempotency key when the content and TTL are unchanged. Repeating the same logical request therefore returns the original snippet instead of creating another one. Changing the content or TTL starts a new logical request.

The client keeps the key so it can retry, but the server must keep the authoritative key-to-result mapping. In-memory mode keeps that mapping in the server process. PostgreSQL mode keeps it in the `idempotency_keys` table so retries still work after a restart and across multiple server instances. The optional Redis cache accelerates reads but never owns the idempotency mapping; PostgreSQL remains authoritative across restarts and pod changes. Redis errors fall back to the local cache and database path.

## 3. REST API

### Browser routes

| Method | Route | Purpose |
|---|---|---|
| `GET` | `/` | Opens the browser form |
| `GET` | `/p/{key}` | Opens a snippet as an HTML page |
| `GET` | `/{key}` | Short HTML link for a snippet |

Missing or expired snippets return HTTP `404`.

### JSON API

Create a snippet:

```http
POST /v1/pastes
Content-Type: application/json
Idempotency-Key: 2f5c9e6a-4f87-4f07-bb3c-8b2c4b6d9c14

{"content":"hello from Pastebin","ttl_seconds":3600}
```

`ttl_seconds` is optional and defaults to 24 hours. The allowed TTL range is 600 seconds to 30 days. Idempotency keys are retained for 1 hour. A successful response is HTTP `201`:

```json
{
  "key": "Ab12Cd34",
  "url": "http://localhost:8080/p/Ab12Cd34",
  "expires_at": "2026-10-31T15:30:00Z"
}
```

Read a snippet:

```http
GET /v1/pastes/Ab12Cd34
```

The response contains `key`, `content`, `created_at`, and `expires_at`. It also includes an `ETag` and a public `Cache-Control` header. Sending the same ETag in `If-None-Match` returns HTTP `304` without the content body.

### Operational endpoints

```text
GET /healthz
GET /readyz
GET /metrics
```

`/metrics` reports request, error, not-found, rate-limit, and cache counters. An optional per-IP limiter can be enabled with `--rate-limit-per-minute`; it is disabled by default for repeatable benchmarks.

## 4. Reliability and safety

```mermaid
flowchart TD
    Q["REST request"] --> L{"Within size and rate limits?"}
    L -- "No" --> E1["413 or 429"]
    L -- "Yes" --> K{"Idempotency key exists?"}
    K -- "Same key + same request" --> R["Replay original result"]
    K -- "Same key + different request" --> E2["422 key reused"]
    K -- "New key or no key" --> W["Create snippet"]
    W --> X{"Storage available?"}
    X -- "No" --> E3["503 unavailable"]
    X -- "Yes" --> OK["201 created"]
```

- Request bodies are limited to 1,100,000 wire bytes and 1 MiB of decompressed snippet content.
- Invalid content or TTL returns HTTP `400`.
- Oversized content returns HTTP `413`.
- A missing or expired snippet returns HTTP `404`.
- Reusing an idempotency key with a different body or TTL returns HTTP `422`.
- Temporary storage or queue overload returns HTTP `503` with retry guidance.
- Idempotency records are retained for 1 hour. PostgreSQL replay checks whether the original snippet has expired; an expired result is not replayed.
- Cleanup runs hourly, but reads always check expiration so expired snippets are never returned just because cleanup has not run yet.
- Large PostgreSQL blob files are removed when their snippets expire. Old orphan files are also removed during cleanup.

## 5. Project structure

```text
src/main/java/kz/kbtu/pastebin/
├── core/
│   ├── PasteService.java             shared persistence and domain rules
│   ├── ReadService.java              read-side application facade
│   ├── WriteService.java             write-side application facade
│   ├── PostgresPasteService.java     optional PostgreSQL/blob adapter
│   ├── KeyGenerator.java             random snippet keys
│   ├── FaultInjector.java            benchmark fault simulation
│   └── ServiceException.java         domain error mapping
├── rest/
│   ├── server/
│   │   ├── NettyRestPastebinServer.java  current REST server
│   │   └── RestPastebinServer.java       JDK REST baseline for comparison
│   ├── client/
│   │   └── RestPastebinClient.java       REST client for tests/benchmarks
│   └── cache/
│       └── SnippetCache.java             bounded REST read cache
├── grpc/                               comparison-only gRPC adapter
├── client/                             shared client/retry abstractions
├── bench/                              benchmark workloads and statistics
└── ServerMain.java                     application entry point

src/main/resources/db/migration/
├── V1__create_pastebin_tables.sql
└── V2__split_large_content.sql

src/test/java/                           JUnit and integration tests
results/                                 benchmark evidence
lib/                                     offline runtime dependencies
```

## 6. Run the REST application

Requirements: JDK 21 and PostgreSQL if database persistence is desired. Maven is optional because IntelliJ includes a bundled Maven installation.

### IntelliJ IDEA

Use the `ServerMain` Application configuration.

Program arguments:

```text
--protocol rest --rest-port 8080 --threads 16 --postgres-url jdbc:postgresql://localhost:5432/pastebin --postgres-user postgres --blob-dir data/blobs
```

Set the password only as an environment variable:

```text
POSTGRES_PASSWORD=admin
```

Run `kz.kbtu.pastebin.ServerMain`, then open:

```text
http://localhost:8080/
```

For in-memory mode, remove the PostgreSQL arguments. The application then uses `PasteService` and does not require a database.

### Windows PowerShell

From the directory containing `pom.xml`:

```powershell
$env:POSTGRES_PASSWORD="admin"

java -cp "target\classes;lib\*" kz.kbtu.pastebin.ServerMain `
  --protocol rest `
  --rest-port 8080 `
  --threads 16 `
  --postgres-url jdbc:postgresql://localhost:5432/pastebin `
  --postgres-user postgres `
  --blob-dir data/blobs
```

The PostgreSQL database `pastebin` must already exist. Flyway creates and upgrades the application tables.

### Shell scripts

```bash
./build.sh
./run_tests.sh
./run_server.sh
```

`run_server.sh` starts REST only. `run_all_benchmarks.sh` explicitly starts both REST and gRPC so the comparison benchmark does not depend on the REST default.

For the easiest Windows run, stop any server already using ports 8080 and 9090, then execute one file:

```powershell
powershell -ExecutionPolicy Bypass -File .\run_benchmarks.ps1
```

The script builds the project, starts REST and gRPC with PostgreSQL, runs throughput and five repeated mixed benchmarks, prints both protocol results, saves CSV files under a timestamped `results\easy-benchmark-*` directory, and stops the temporary server. Use `-InMemory` for a faster non-PostgreSQL comparison, or use `-RestPort 8180 -GrpcPort 9190` if the default ports are busy.

## 7. Build and test

Maven build with generated gRPC sources:

```text
mvn -Pgrpc-java clean test
```

The normal test suite covers validation, idempotency, concurrent duplicate requests, retries, lost responses, timeouts, gzip, 1 MiB payloads, REST behavior, and Protobuf compatibility. The PostgreSQL integration test is opt-in and uses an isolated schema:

```text
mvn -Pgrpc-java -Dpostgres.integration=true -Dpostgres.url=jdbc:postgresql://localhost:5432/postgres -Dpostgres.user=postgres -Dpostgres.password=<local-password> -Dtest=PostgresPasteServiceIntegrationTest test
```

## 8. REST versus gRPC comparison model

The following diagram is intentionally separate from the current REST architecture. It shows the second adapter used only to compare protocols over the same business logic and storage choices.

```mermaid
flowchart LR
    B["Browser"] --> R["REST / JSON\ncurrent application"]
    G["gRPC benchmark client"] --> H["gRPC / HTTP-2\ncomparison adapter"]
    R --> S["Shared PasteService"]
    H --> S
    S --> D["Same PostgreSQL adapter"]
```

REST is the public and browser-facing interface. gRPC is retained so the project can measure protocol overhead under the same service logic. It is not required to run the website.

Benchmark commands:

```text
java -cp "target/classes;lib/*" kz.kbtu.pastebin.bench.Benchmark throughput --host 127.0.0.1 --grpc-port 9090 --rest-port 8080 --out results/run
java -cp "target/classes;lib/*" kz.kbtu.pastebin.bench.Benchmark mixed --host 127.0.0.1 --grpc-port 9090 --rest-port 8080 --repeats 5 --out results/mixed-repeated
```

For these commands, start the server explicitly with:

```text
--protocol both --grpc-port 9090 --rest-port 8080
```

The mixed workload is 80% GET 1 KB, 15% GET 64 KB, and 5% POST 1 KB. Each worker has its own client connection and deterministic random stream. Results should be reported as medians, not as a single best run.

### Existing comparison results

These results compare the final Netty REST server with the hand-built Netty gRPC adapter. They are measurements of this implementation on localhost, not universal protocol constants.

| Operation | gRPC median | REST median | Errors |
|---|---:|---:|---:|
| GET 1 KB | 29,485 req/s | 27,076 req/s | 0 / 0 |
| POST 1 KB | 22,849 req/s | 21,271 req/s | 0 / 0 |
| GET 64 KB | 5,822 req/s | 9,928 req/s | 0 / 0 |

The 64 KB result shows REST ahead in this implementation. The result does not establish a universal winner; workload, runtime, persistence, TLS, and server tuning all matter.

Raw benchmark evidence is stored under `results/`, including repeated throughput, PostgreSQL mixed runs, and TLS runs.

## 9. Complete benchmark history

All measurements below were collected on localhost with the client and server running on the same small machine. They compare this implementation, not universal REST or gRPC limits. Unless noted otherwise, the test used eight workers, no TLS, and no gzip.

### Latency

The latency benchmark used sequential requests after warm-up. It reports p50, p95, and p99; the 1 MB POST cases had only 39 samples, so their p99 was intentionally left blank.

| Operation | Payload | gRPC p50 / p95 / p99 ms | REST p50 / p95 / p99 ms | Samples |
|---|---:|---:|---:|---:|
| GET | 100 B | 0.435 / 0.934 / 1.148 | 0.443 / 0.910 / 1.259 | 1,998 |
| POST | 100 B | 0.315 / 0.455 / 0.567 | 0.378 / 0.627 / 0.769 | 1,998 |
| GET | 1 KB | 0.237 / 0.316 / 0.380 | 0.254 / 0.323 / 0.383 | 1,998 |
| POST | 1 KB | 0.217 / 0.293 / 0.356 | 0.276 / 0.366 / 0.484 | 1,998 |
| GET | 10 KB | 0.207 / 0.269 / 0.332 | 0.272 / 0.344 / 0.402 | 1,998 |
| POST | 10 KB | 0.223 / 0.305 / 0.369 | 0.313 / 0.463 / 0.736 | 1,998 |
| GET | 64 KB | 0.334 / 0.486 / 0.758 | 0.529 / 0.695 / 0.918 | 600 |
| GET | 1 MB | 3.533 / 7.340 / 25.040 | 6.309 / 22.339 / 33.242 | 150 |

The result generally favors gRPC for small uncached requests. The difference is measured in fractions of a millisecond locally, so persistence, caching, compression, and network distance can dominate it.

### Wire payload size

The payload benchmark used a warm connection and counted application-level request and response bytes, excluding IP/TCP headers. For GET, the response includes the snippet content; for POST, the request includes it.

| Operation | Payload | gRPC request / response bytes | REST request / response bytes |
|---|---:|---:|---:|
| GET | 100 B | 40 / 205 | 99 / 320 |
| POST | 100 B | 174 / 110 | 333 / 205 |
| GET | 1 KB | 40 / 1,112 | 99 / 1,233 |
| POST | 1 KB | 1,075 / 110 | 1,246 / 205 |
| GET | 64 KB | 40 / 64,140 | 99 / 65,093 |
| POST | 64 KB | 64,103 / 110 | 65,106 / 205 |
| GET | 1 MB | 42 / 1,000,761 | 99 / 1,013,854 |
| POST | 1 MB | 1,000,723 / 113 | 1,013,867 / 206 |

gRPC uses fewer framing and header bytes, especially for very small messages. For large snippets, the content itself dominates the transfer and the relative difference becomes small.

### Repeated in-memory throughput

The final repeated baseline used five runs. The table reports the median requests per second, with the observed minimum and maximum shown as a spread. All runs reported zero errors.

| Operation | gRPC median (min-max) | REST median (min-max) |
|---|---:|---:|
| GET 1 KB | 29,485 (21,829-29,728) | 27,076 (24,532-27,444) |
| POST 1 KB | 22,849 (20,553-27,395) | 21,271 (20,769-22,760) |
| GET 64 KB | 5,822 (4,257-6,164) | 9,928 (9,007-10,977) |

The 64 KB GET result favors REST in this implementation. That is why the project does not claim that gRPC is universally faster.

### Mixed read-heavy workload

The mixed workload was 80% GET 1 KB, 15% GET 64 KB, and 5% POST 1 KB with eight workers. The five-run in-memory medians were 24,128 req/s for gRPC and 20,034 req/s for REST, with zero errors in every run.

The five-run PostgreSQL-backed median was 13,834 req/s for gRPC and 12,255 req/s for REST, also with zero errors. This result includes HikariCP, SQL operations, idempotency persistence, and PostgreSQL/blob-storage costs, so it is not directly comparable to the in-memory baseline. It is labeled preliminary because it is a local demo-persistence measurement, not a production database capacity test.

### Reliability and retries

The reliability benchmark ran 2,000 logical creates per mode with 15% failures before processing and 15% lost responses.

| Protocol | Client mode | Succeeded | Failed | Stored | Duplicates | Mean / p99 ms |
|---|---|---:|---:|---:|---:|---:|
| gRPC | No retry | 1,449 | 551 | 1,711 | 0 | 0.574 / 1.537 |
| REST | No retry | 1,410 | 590 | 1,696 | 0 | 0.710 / 1.891 |
| gRPC | Retry with key | 1,991 | 9 | 2,000 | 0 | 1.803 / 19.410 |
| REST | Retry with key | 1,984 | 16 | 1,998 | 0 | 1.880 / 22.059 |
| gRPC | Retry without key | 1,984 | 16 | 2,337 | 337 | 1.671 / 21.057 |
| REST | Retry without key | 1,984 | 16 | 2,367 | 367 | 1.859 / 22.834 |

The important result is the duplicate behavior: retrying a create with the same idempotency key avoids duplicates, while retrying without a key creates them.

### TLS throughput

The TLS run used a local self-signed PKCS12 certificate with localhost and 127.0.0.1 SANs. It was a single run, not a repeated confidence interval.

| Operation | gRPC req/s | REST req/s | gRPC p50 / p99 ms | REST p50 / p99 ms | Errors |
|---|---:|---:|---:|---:|---:|
| GET 1 KB | 25,239 | 25,569 | 0.268 / 0.956 | 0.294 / 0.612 | 0 / 0 |
| POST 1 KB | 24,653 | 21,823 | 0.291 / 0.643 | 0.343 / 0.566 | 0 / 0 |
| GET 64 KB | 5,301 | 8,829 | 1.446 / 2.865 | 0.872 / 1.930 | 0 / 0 |

### Compression

Gzip reduced transfer size substantially for repetitive text, but it increased latency on localhost because compression and decompression consumed CPU. In the latency run, 1 MB GET p50 was 73.436 ms for gRPC and 76.918 ms for REST with gzip, compared with 3.533 ms and 6.309 ms without gzip. Compression should therefore be evaluated with realistic network bandwidth and CPU limits rather than assumed to be universally beneficial.

### Generated grpc-java

The Maven profile also ran the standard generated grpc-java adapter separately from the hand-built Netty gRPC adapter. The generated-stub measurements were:

| Operation | Payload | Mean ms | p50 ms | p95 ms |
|---|---:|---:|---:|---:|
| GET | 1 KB | 0.855 | 0.798 | 1.199 |
| POST | 1 KB | 0.650 | 0.618 | 0.882 |
| GET | 64 KB | 0.708 | 0.680 | 0.919 |
| POST | 64 KB | 0.891 | 0.810 | 1.093 |

These values must not be mixed into the hand-built gRPC comparison because they use a different adapter and measurement path.

## 10. Scope and limitations

- The default demo is one REST process; `sis4/` adds a Kubernetes deployment/HPA template but has not yet been run against a cluster.
- PostgreSQL is an optional demo persistence adapter. The local blob directory demonstrates the storage split but is not managed S3.
- The local cache is bounded. Setting `REDIS_HOST` enables the Redis-backed shared cache used by the SIS #4 deployment template.
- The server defaults to `0.0.0.0` for containers; override it with `-Dpastebin.bind=127.0.0.1` for loopback-only local runs.
- TLS support exists for local runs, but the browser demo and standard run configuration use HTTP unless TLS options are supplied.
- The measurements use localhost and a small machine; they do not prove the SIS #1 production p99 target.
- The browser never needs to call the gRPC port directly.
