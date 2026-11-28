-- VARIANT V1: tuned schema and indexes, NOT partitioned ("after indexing").
DROP SCHEMA IF EXISTS v1 CASCADE;
CREATE SCHEMA v1;
SET search_path = v1, public;
SET synchronous_commit = off;
SET maintenance_work_mem = '512MB';

-- The lookup column is the primary key: no surrogate id, one index less, one fewer column per row.
CREATE TABLE snippets (
  paste_key  varchar(8)  PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  content    text        NOT NULL,
  CHECK (expires_at > created_at)
);
-- Only for the cleanup job (range scan on expires_at). Not used by reads.
CREATE INDEX snippets_expires_idx ON snippets (expires_at);

-- fillfactor 85: the row is updated once (paste_key is filled in) and the update can stay on the same page (HOT update).
CREATE TABLE idempotency_keys (
  idem_key    varchar(36) PRIMARY KEY,
  fingerprint char(64)    NOT NULL,
  paste_key   varchar(8),
  created_at  timestamptz NOT NULL DEFAULT now()
) WITH (fillfactor = 85, autovacuum_vacuum_scale_factor = 0.02);
CREATE INDEX idem_created_idx ON idempotency_keys (created_at);

INSERT INTO snippets (paste_key, created_at, expires_at, content)
SELECT paste_key, created_at, expires_at, content FROM v0.snippets;
INSERT INTO idempotency_keys (idem_key, fingerprint, paste_key, created_at)
SELECT idem_key, fingerprint, paste_key, created_at FROM v0.idempotency_keys;

VACUUM (ANALYZE) snippets;
VACUUM (ANALYZE) idempotency_keys;
