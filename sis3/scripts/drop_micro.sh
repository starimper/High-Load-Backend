#!/bin/bash
# Micro-test: cost of removing 1.1M expired rows from one fully expired daily partition (DROP) vs DELETE of the same rows.
source "$(dirname "$0")/pg_common.sh"
psqlp -q <<'SQL'
DROP TABLE IF EXISTS public.scratch_part, public.scratch_del;
CREATE TABLE public.scratch_part (LIKE v1.snippets INCLUDING ALL);
INSERT INTO public.scratch_part SELECT paste_key,created_at,now()-interval '1 hour',content FROM v1.snippets LIMIT 1100000;
CREATE TABLE public.scratch_del (LIKE public.scratch_part INCLUDING ALL);
INSERT INTO public.scratch_del SELECT * FROM public.scratch_part;
CHECKPOINT;
SQL
for m in DROP DELETE; do
  LSN0=$(psqlp -Atc "select pg_current_wal_lsn()"); T0=$(date +%s.%N)
  if [ $m = DROP ]; then psqlp -c "DROP TABLE public.scratch_part" ; else psqlp -c "DELETE FROM public.scratch_del WHERE expires_at <= now()"; fi
  T1=$(date +%s.%N)
  echo "$m seconds=$(echo "$T1 - $T0" | bc) wal_mb=$(psqlp -Atc "select round(pg_wal_lsn_diff(pg_current_wal_lsn(),'$LSN0')/1e6,1)")"
done
psqlp -c "DROP TABLE IF EXISTS public.scratch_del"
