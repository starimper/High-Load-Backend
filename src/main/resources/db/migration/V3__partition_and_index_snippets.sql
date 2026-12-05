-- SIS #3: the dominant read is a point lookup by paste_key.  Hash partitioning
-- keeps that lookup on one partition while spreading hot keys across indexes.
-- The application always supplies paste_key, so the planner can prune to one
-- hash partition. A future modulus change requires a planned repartition.
CREATE TABLE IF NOT EXISTS snippets_partitioned (
  paste_key varchar(8) NOT NULL,
  created_at timestamptz NOT NULL,
  expires_at timestamptz NOT NULL,
  size_bytes integer NOT NULL,
  content text,
  blob_id uuid,
  PRIMARY KEY (paste_key, created_at)
) PARTITION BY HASH (paste_key);

DO $$
DECLARE i integer;
BEGIN
  FOR i IN 0..15 LOOP
    EXECUTE format('CREATE TABLE IF NOT EXISTS snippets_p%1$s PARTITION OF snippets_partitioned FOR VALUES WITH (MODULUS 16, REMAINDER %1$s)', i);
    EXECUTE format('CREATE UNIQUE INDEX IF NOT EXISTS snippets_p%1$s_key_uq ON snippets_p%1$s (paste_key)', i);
  END LOOP;
END $$;

-- Flyway runs before the application starts, but another application instance
-- may still be serving traffic.  Lock the source table before the rename and
-- copy so a concurrent INSERT cannot be lost during the cutover.
DO $$
DECLARE
  schema_name text := current_schema();
  old_count bigint;
  new_count bigint;
BEGIN
  IF to_regclass(format('%I.snippets', schema_name)) IS NOT NULL
     AND to_regclass(format('%I.snippets_legacy', schema_name)) IS NULL THEN
    EXECUTE 'LOCK TABLE snippets IN ACCESS EXCLUSIVE MODE';
    ALTER TABLE snippets RENAME TO snippets_legacy;
    INSERT INTO snippets_partitioned(paste_key, created_at, expires_at, size_bytes, content, blob_id)
      SELECT paste_key, created_at, expires_at, size_bytes, content, blob_id FROM snippets_legacy;
    SELECT count(*) INTO old_count FROM snippets_legacy;
    SELECT count(*) INTO new_count FROM snippets_partitioned;
    IF old_count <> new_count THEN
      RAISE EXCEPTION 'SIS3 cutover validation failed: copied %, expected %', new_count, old_count;
    END IF;
  END IF;
END $$;

ALTER TABLE snippets_partitioned RENAME TO snippets;

CREATE INDEX IF NOT EXISTS snippets_lookup_idx
  ON snippets (paste_key, expires_at) INCLUDE (created_at, blob_id, size_bytes);
CREATE INDEX IF NOT EXISTS snippets_expiry_idx ON snippets (expires_at);

-- The legacy table is retained for one release as a rollback safety net.  It is
-- read-only and can be dropped after validation with the supplied maintenance SQL.
