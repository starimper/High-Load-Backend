-- VARIANTS P31 (daily partitions) and P6 (weekly partitions): snippets partitioned by RANGE (expires_at).
-- Usage: psql -v schema=p31 -v days=1 -f 03_partitioned.sql      (days = width of one partition)
\set ON_ERROR_STOP on
DROP SCHEMA IF EXISTS :schema CASCADE;
CREATE SCHEMA :schema;
SET search_path = :schema, public;
SET synchronous_commit = off;
SET maintenance_work_mem = '512MB';

-- PostgreSQL requires the partition column in every unique constraint, so the primary key is (paste_key, expires_at).
-- This does NOT make paste_key unique across partitions: the application checks it under an advisory lock (see pgbench/write_part.sql).
CREATE TABLE snippets (
  paste_key  varchar(8)  NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  content    text        NOT NULL,
  PRIMARY KEY (paste_key, expires_at)
) PARTITION BY RANGE (expires_at);

-- Partitions cover [today - 3 days, today + 34 days): max TTL is 30 days, plus the not-yet-cleaned backlog.
CREATE OR REPLACE FUNCTION public.make_partitions(sch text, width_days int) RETURNS int
LANGUAGE plpgsql AS $$
DECLARE d timestamptz := date_trunc('day', now() - interval '3 days'); n int := 0;
BEGIN
  WHILE d < date_trunc('day', now()) + interval '34 days' LOOP
    EXECUTE format('CREATE TABLE %I.snippets_%s PARTITION OF %I.snippets FOR VALUES FROM (%L) TO (%L)',
                   sch, to_char(d, 'YYYYMMDD'), sch, d, d + width_days * interval '1 day');
    d := d + width_days * interval '1 day'; n := n + 1;
  END LOOP;
  RETURN n;
END $$;
SELECT public.make_partitions(:'schema', :days) AS partitions_created;

CREATE TABLE idempotency_keys (
  idem_key    varchar(36) PRIMARY KEY,
  fingerprint char(64)    NOT NULL,
  paste_key   varchar(8),
  created_at  timestamptz NOT NULL DEFAULT now()
) WITH (fillfactor = 85, autovacuum_vacuum_scale_factor = 0.02);
CREATE INDEX idem_created_idx ON idempotency_keys (created_at);

INSERT INTO snippets (paste_key, created_at, expires_at, content)
SELECT paste_key, created_at, expires_at, content FROM v1.snippets;
INSERT INTO idempotency_keys SELECT idem_key, fingerprint, paste_key, created_at FROM v1.idempotency_keys;

VACUUM (ANALYZE) snippets;
VACUUM (ANALYZE) idempotency_keys;
