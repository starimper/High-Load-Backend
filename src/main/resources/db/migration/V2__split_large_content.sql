ALTER TABLE snippets ALTER COLUMN content DROP NOT NULL;
ALTER TABLE snippets ADD COLUMN IF NOT EXISTS size_bytes integer;
ALTER TABLE snippets ADD COLUMN IF NOT EXISTS blob_id uuid;
UPDATE snippets SET size_bytes = octet_length(content) WHERE size_bytes IS NULL AND content IS NOT NULL;
ALTER TABLE snippets ALTER COLUMN size_bytes SET NOT NULL;
CREATE INDEX IF NOT EXISTS snippets_blob_idx ON snippets(blob_id) WHERE blob_id IS NOT NULL;
