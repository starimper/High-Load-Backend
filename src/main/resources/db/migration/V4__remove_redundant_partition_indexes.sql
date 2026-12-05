-- V3 already creates a unique paste_key index in every hash partition.  The
-- inherited primary key on (paste_key, created_at) duplicates that lookup index
-- and adds write/WAL/index-storage cost without enforcing a useful invariant.
ALTER TABLE snippets DROP CONSTRAINT IF EXISTS snippets_partitioned_pkey;
DROP INDEX IF EXISTS snippets_lookup_idx;
