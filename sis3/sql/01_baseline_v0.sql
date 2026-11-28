-- VARIANT V0: the naive first version ("before"). Surrogate id, NO index on the lookup columns.
DROP SCHEMA IF EXISTS v0 CASCADE;
CREATE SCHEMA v0;
SET search_path = v0, public;
SET synchronous_commit = off;

CREATE TABLE snippets (
  id         bigserial PRIMARY KEY,
  paste_key  varchar(8) NOT NULL,
  content    text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL
);
CREATE TABLE idempotency_keys (
  id          bigserial PRIMARY KEY,
  idem_key    varchar(200) NOT NULL,
  fingerprint varchar(64) NOT NULL,
  paste_key   varchar(8),
  created_at  timestamptz NOT NULL DEFAULT now()
);

SELECT setseed(0.42);
-- 2,000,000 live snippets. TTL mix: 5% 10 min, 15% 1 h, 40% 1 day, 25% 7 days, 15% 30 days.
-- Every row has a random age in [0, ttl), so the table looks like a steady state.
INSERT INTO snippets (paste_key, content, created_at, expires_at)
SELECT key_of(c.i), c.i::text || E'\n' || p.body,
       now() - c.age_s * interval '1 second',
       now() + (c.ttl - c.age_s) * interval '1 second'
FROM (SELECT b.i, b.ttl, b.ttl * random() AS age_s
      FROM (SELECT a.i, CASE WHEN a.r <= .05 THEN 600 WHEN a.r <= .20 THEN 3600 WHEN a.r <= .60 THEN 86400
                             WHEN a.r <= .85 THEN 604800 ELSE 2592000 END AS ttl
            FROM (SELECT i, random() AS r FROM generate_series(1, 2000000) i) a) b) c
JOIN public.text_pool p ON p.id = 1 + (c.i::bigint * 7919) % 4000;

-- 300,000 expired rows that the hourly cleanup has not removed yet (expired during the last 48 h).
INSERT INTO snippets (paste_key, content, created_at, expires_at)
SELECT key_of(g.i), g.i::text || E'\n' || p.body,
       g.exp - interval '1 day',
       g.exp
FROM (SELECT i, now() - (60 + 172740 * random()) * interval '1 second' AS exp
      FROM generate_series(2000001, 2300000) i) g
JOIN public.text_pool p ON p.id = 1 + (g.i::bigint * 7919) % 4000;

-- 500,000 idempotency keys created during the last 24 hours (retention window of SIS #1).
INSERT INTO idempotency_keys (idem_key, fingerprint, paste_key, created_at)
SELECT md5(i::text)::uuid::text, md5(i::text) || md5((i + 1)::text), key_of(i),
       now() - 86400 * random() * interval '1 second'
FROM generate_series(1, 500000) i;

ANALYZE snippets; ANALYZE idempotency_keys;
