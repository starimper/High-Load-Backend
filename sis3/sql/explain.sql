-- EXPLAIN (ANALYZE, BUFFERS) for every query of the workload. Run with:  PGOPTIONS='-c search_path=<variant>,public' psql -f explain.sql
\set key 1234567
\echo '=== Q1 GET existing snippet: SELECT ... WHERE paste_key = $1 AND expires_at > now() ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS, TIMING, SUMMARY) SELECT paste_key, content, created_at, expires_at FROM snippets WHERE paste_key = key_of(:key) AND expires_at > now();
\echo '=== Q2 GET missing key (404) ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS, TIMING, SUMMARY) SELECT paste_key, content, created_at, expires_at FROM snippets WHERE paste_key = key_of(3500000000) AND expires_at > now();
\echo '=== Q3 GET expired-but-not-cleaned snippet (404 through the expires_at filter) ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS, TIMING, SUMMARY) SELECT paste_key, content, created_at, expires_at FROM snippets WHERE paste_key = key_of(2100000) AND expires_at > now();
\echo '=== Q4 idempotency lookup by key ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS, TIMING, SUMMARY) SELECT paste_key, fingerprint FROM idempotency_keys WHERE idem_key = md5('4242')::uuid::text;
\echo '=== Q5 create: idempotency claim, snippet insert, idempotency update (rolled back) ==='
BEGIN;
EXPLAIN (ANALYZE, BUFFERS, COSTS, TIMING, SUMMARY) INSERT INTO idempotency_keys (idem_key, fingerprint, created_at) VALUES (md5('777777777')::uuid::text, md5('1'), now()) ON CONFLICT DO NOTHING;
EXPLAIN (ANALYZE, BUFFERS, COSTS, TIMING, SUMMARY) INSERT INTO snippets (paste_key, created_at, expires_at, content) SELECT key_of(777777777), now(), now() + interval '1 day', body FROM public.text_pool WHERE id = 17 ON CONFLICT DO NOTHING;
EXPLAIN (ANALYZE, BUFFERS, COSTS, TIMING, SUMMARY) UPDATE idempotency_keys SET paste_key = key_of(777777777) WHERE idem_key = md5('777777777')::uuid::text;
ROLLBACK;
\echo '=== Q6 cleanup: DELETE expired snippets (rolled back; WAL shown) ==='
BEGIN;
EXPLAIN (ANALYZE, BUFFERS, WAL, COSTS, TIMING, SUMMARY) DELETE FROM snippets WHERE expires_at <= now();
ROLLBACK;
\echo '=== Q7 cleanup of idempotency keys older than 24 h (rolled back) ==='
BEGIN;
EXPLAIN (ANALYZE, BUFFERS, WAL, COSTS, TIMING, SUMMARY) DELETE FROM idempotency_keys WHERE created_at < now() - interval '24 hours';
ROLLBACK;
