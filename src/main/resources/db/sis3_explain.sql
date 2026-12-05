-- Run with: psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f db/sis3_explain.sql
-- Replace the sample key with a real key from the workload.
SET track_io_timing = on;

EXPLAIN (ANALYZE, BUFFERS, WAL, SETTINGS, VERBOSE)
SELECT paste_key, content, blob_id, created_at, expires_at
FROM snippets
WHERE paste_key = 'Ab12Cd34' AND expires_at > now();

EXPLAIN (ANALYZE, BUFFERS, SETTINGS)
SELECT paste_key, content, blob_id, created_at, expires_at
FROM snippets
WHERE paste_key = 'Missing1' AND expires_at > now();

EXPLAIN (ANALYZE, BUFFERS, SETTINGS)
SELECT paste_key, content, blob_id, created_at, expires_at
FROM snippets
WHERE paste_key = 'Expired1' AND expires_at > now();

EXPLAIN (ANALYZE, BUFFERS, SETTINGS)
SELECT paste_key, fingerprint
FROM idempotency_keys
WHERE idem_key = '00000000-0000-0000-0000-000000000001';

EXPLAIN (ANALYZE, BUFFERS, WAL, SETTINGS, VERBOSE)
SELECT paste_key, content, blob_id, created_at, expires_at
FROM snippets
WHERE expires_at <= now()
ORDER BY expires_at
LIMIT 1000;

EXPLAIN (ANALYZE, BUFFERS, SETTINGS)
SELECT count(*) FROM snippets WHERE expires_at > now();

EXPLAIN (ANALYZE, BUFFERS, SETTINGS)
SELECT content, count(*)
FROM snippets
WHERE expires_at > now()
GROUP BY content;

BEGIN;
EXPLAIN (ANALYZE, BUFFERS, WAL, SETTINGS, VERBOSE)
INSERT INTO snippets(paste_key, created_at, expires_at, size_bytes, content, blob_id)
VALUES ('ZZ99yy88', now(), now() + interval '1 hour', 11, 'benchmark row', NULL)
ON CONFLICT DO NOTHING;

EXPLAIN (ANALYZE, BUFFERS, WAL, SETTINGS, VERBOSE)
INSERT INTO idempotency_keys(idem_key, fingerprint, created_at)
VALUES ('00000000-0000-0000-0000-000000000002', repeat('a', 64), now())
ON CONFLICT (idem_key) DO NOTHING;

EXPLAIN (ANALYZE, BUFFERS, WAL, SETTINGS, VERBOSE)
UPDATE idempotency_keys
SET paste_key = 'ZZ99yy88'
WHERE idem_key = '00000000-0000-0000-0000-000000000002';
ROLLBACK;
