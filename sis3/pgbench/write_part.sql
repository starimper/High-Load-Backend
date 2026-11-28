-- POST on the time-partitioned table: key uniqueness across partitions is checked by the application under an advisory lock
\set n random(100000000, 2000000000)
\set pid random(1, 4000)
\set t random(1, 100)
BEGIN;
INSERT INTO idempotency_keys (idem_key, fingerprint, created_at) VALUES (md5(:n::text)::uuid::text, md5(:pid::text) || md5(:n::text), now()) ON CONFLICT DO NOTHING;
SELECT pg_advisory_xact_lock(hashtextextended(key_of(:n), 0));
INSERT INTO snippets (paste_key, created_at, expires_at, content)
  SELECT key_of(:n), now(), now() + (CASE WHEN :t <= 5 THEN 600 WHEN :t <= 20 THEN 3600 WHEN :t <= 60 THEN 86400 WHEN :t <= 85 THEN 604800 ELSE 2592000 END) * interval '1 second', body
  FROM public.text_pool WHERE id = :pid
  AND NOT EXISTS (SELECT 1 FROM snippets s WHERE s.paste_key = key_of(:n));
UPDATE idempotency_keys SET paste_key = key_of(:n) WHERE idem_key = md5(:n::text)::uuid::text;
END;
