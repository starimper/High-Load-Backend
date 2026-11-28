#!/usr/bin/env bash
# Experiment 6: hash partitioning (H16) vs V1 on the same data, plus a repeat of V1 (v1b) to show run-to-run variation.
source "$(dirname "$0")/pg_common.sh"
S=/mnt/user-data/outputs/sis3/scripts
psqlp -q -f /mnt/user-data/outputs/sis3/sql/04_hash_partitioned.sql
run() { local label=$1 schema=$2 mode=$3 dur=$4; shift 4; psqlp -c "CHECKPOINT" >/dev/null; env "$@" DURATION=$dur bash $S/run_pgbench.sh $label $schema $mode >/dev/null; python3 $S/analyze.py $label $mode $dur | cut -c1-230; }
for pair in v1b:v1 h16:h16; do
  l=${pair%%:*}; v=${pair##*:}
  psqlp -Atc "select sum(pg_prewarm(c.oid)) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='$v' and c.relkind in ('r','i')" >/dev/null
  CLIENTS=8 DURATION=45 bash $S/run_pgbench.sh warm_$l $v reads >/dev/null
  run ${l}_nfr  $v mixed 90 RATE=1050 CLIENTS=16
  run ${l}_peak $v mixed 90 RATE=3150 CLIENTS=16
  run ${l}_sat_reads  $v reads  45 CLIENTS=16
  run ${l}_sat_writes $v writes 45 CLIENTS=16
done
echo HASH_DONE
