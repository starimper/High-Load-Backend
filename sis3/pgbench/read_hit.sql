-- GET of an existing, live snippet (same statement as PostgresPasteService.get)
\set n random(1, 2000000)
SELECT paste_key, content, created_at, expires_at FROM snippets WHERE paste_key = key_of(:n) AND expires_at > now();
