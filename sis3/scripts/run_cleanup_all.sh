#!/bin/bash
# Experiment 4 (controlled rerun). Every case gets the SAME backlog: 1,000,000 expired rows (1.6 GB of bodies), created fresh,
# the table VACUUMed/ANALYZEd, autovacuum idle, cache warm, then 1,000 reads/s for 60 s with the cleanup starting at t=20 s.
cd /mnt/user-data/outputs/sis3
source scripts/pg_common.sh
N=1000000
idle() { for i in $(seq 1 60); do c=$(psqlp -Atc "select count(*) from pg_stat_activity where backend_type='autovacuum worker'"); [ "$c" = 0 ] && break; sleep 5; done; }
warm() { psqlp -Atc "select sum(pg_prewarm(c.oid)) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='$1' and c.relkind in ('r','i');" >/dev/null; }
run() { warm $2; idle; psqlp -c "CHECKPOINT" >/dev/null; RATE=1000 CLIENTS=16 DURATION=25 bash scripts/run_pgbench.sh warm_$1 $2 reads >/dev/null 2>&1; bash scripts/run_cleanup.sh "$@"; }
# v1: clean slate (remove anything expired), then add the backlog
psqlp -q -c "DELETE FROM v1.snippets WHERE expires_at <= now()" -c "VACUUM ANALYZE v1.snippets"
for strat in big_delete batch_delete; do
  psqlp -q -c "INSERT INTO v1.snippets SELECT key_of(100000000+s.g), s.e - interval '1 day', s.e, p.body FROM (SELECT g, now() - random()*interval '2 days' - interval '1 minute' AS e FROM generate_series(1,$N) g) s JOIN public.text_pool p ON p.id = 1 + (s.g::bigint*7919)%4000 ON CONFLICT DO NOTHING" -c "VACUUM ANALYZE v1.snippets"
  run cleanup_v1_${strat%_delete} v1 $strat
done
# p31: the backlog is one fully expired daily partition (yesterday-and-before), the way it looks in steady state
D1=$(date -d 'today 00:00' '+%Y-%m-%d 00:00:00+05'); D0=$(date -d 'yesterday 00:00' '+%Y-%m-%d 00:00:00+05')
psqlp -q -c "CREATE TABLE p31.snippets_old PARTITION OF p31.snippets FOR VALUES FROM ('$D0') TO ('$D1')" \
  -c "INSERT INTO p31.snippets SELECT key_of(200000000+s.g), s.e - interval '1 day', s.e, p.body FROM (SELECT g, '$D0'::timestamptz + random()*interval '1 day' AS e FROM generate_series(1,$N) g) s JOIN public.text_pool p ON p.id = 1 + (s.g::bigint*7919)%4000" \
  -c "VACUUM ANALYZE p31.snippets_old"
run cleanup_p31_drop p31 drop_partitions
echo CLEANUP_DONE
