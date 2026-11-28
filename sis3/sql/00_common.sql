-- Helpers shared by all variants (run once).
-- key_of(n): deterministic, random-looking 8-character [A-Za-z0-9] key (stand-in for the SecureRandom keys of SIS #1,
-- so that the load generator can compute the key of any row number without a lookup).
CREATE OR REPLACE FUNCTION key_of(n bigint) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS
$$ SELECT translate(substr(encode(sha256(int8send(n)), 'base64'), 1, 8), '+/', 'Zz') $$;

-- Pool of 4,000 snippet bodies (log-normal sizes, median ~0.8 KB, mean ~1.6 KB, max 64 KB).
CREATE TABLE IF NOT EXISTS text_pool (id int PRIMARY KEY, body text NOT NULL);
