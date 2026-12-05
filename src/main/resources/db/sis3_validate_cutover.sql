-- SIS3 post-migration validation. Run on the primary before removing snippets_legacy.
-- This script is read-only and intentionally does not drop anything.
\set ON_ERROR_STOP on
SELECT current_database() AS database, current_schema() AS schema, version();

SELECT 'row_count' AS check_name,
       (SELECT count(*) FROM snippets) AS active_rows,
       (SELECT count(*) FROM snippets_legacy) AS legacy_rows,
       (SELECT count(*) FROM snippets) = (SELECT count(*) FROM snippets_legacy) AS passed;

SELECT 'missing_keys' AS check_name, count(*) AS failures
FROM snippets_legacy l
LEFT JOIN snippets n USING (paste_key)
WHERE n.paste_key IS NULL;

SELECT 'mismatched_rows' AS check_name, count(*) AS failures
FROM snippets_legacy l
JOIN snippets n USING (paste_key)
WHERE l.created_at <> n.created_at
   OR l.expires_at <> n.expires_at
   OR l.size_bytes <> n.size_bytes
   OR coalesce(l.blob_id::text, '') <> coalesce(n.blob_id::text, '')
   OR coalesce(l.content, '') <> coalesce(n.content, '');

SELECT 'duplicate_keys' AS check_name, count(*) AS failures
FROM (SELECT paste_key FROM snippets GROUP BY paste_key HAVING count(*) > 1) d;

-- After backups, validation, and a rollback decision, an operator may run:
-- DROP TABLE snippets_legacy;
