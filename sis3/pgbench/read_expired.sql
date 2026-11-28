-- GET of a snippet that is expired but not yet removed by the cleanup job (404 through the expires_at filter)
\set n random(2000001, 2300000)
SELECT paste_key, content, created_at, expires_at FROM snippets WHERE paste_key = key_of(:n) AND expires_at > now();
