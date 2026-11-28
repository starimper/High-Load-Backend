-- GET of a key that does not exist (404)
\set n random(3000000000, 4000000000)
SELECT paste_key, content, created_at, expires_at FROM snippets WHERE paste_key = key_of(:n) AND expires_at > now();
