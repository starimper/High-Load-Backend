-- VARIANT H16: snippets HASH-partitioned by paste_key (16 partitions). A GET knows paste_key, so it touches exactly one partition,
-- and the primary key is just paste_key, so the database still guarantees global uniqueness (no advisory lock needed).
-- Cleanup stays a batched DELETE (hash partitions do not follow time).  Usage: psql -f 04_hash_partitioned.sql
\set ON_ERROR_STOP on
DROP SCHEMA IF EXISTS h16 CASCADE;
CREATE SCHEMA h16;
SET search_path = h16, public;
SET synchronous_commit = off;
SET maintenance_work_mem = '512MB';
CREATE TABLE snippets (
  paste_key  varchar(8)  PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  content    text        NOT NULL,
  CHECK (expires_at > created_at)
) PARTITION BY HASH (paste_key);
SELECT format('CREATE TABLE snippets_%s PARTITION OF snippets FOR VALUES WITH (MODULUS 16, REMAINDER %s)', r, r) FROM generate_series(0,15) r \gexec
CREATE INDEX snippets_expires_idx ON snippets (expires_at);
CREATE TABLE idempotency_keys (
  idem_key    varchar(36) PRIMARY KEY,
  fingerprint char(64)    NOT NULL,
  paste_key   varchar(8),
  created_at  timestamptz NOT NULL DEFAULT now()
) WITH (fillfactor = 85, autovacuum_vacuum_scale_factor = 0.02);
CREATE INDEX idem_created_idx ON idempotency_keys (created_at);
INSERT INTO snippets SELECT paste_key, created_at, expires_at, content FROM v1.snippets;
INSERT INTO idempotency_keys SELECT idem_key, fingerprint, paste_key, created_at FROM v1.idempotency_keys;
VACUUM (ANALYZE) snippets;
VACUUM (ANALYZE) idempotency_keys;
