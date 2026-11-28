#!/usr/bin/env bash
# Experiment 1-3: before/after for indexes and partitioning (V0, V1, P31, P6) on the primary, no replica, direct connections.
source "$(dirname "$0")/pg_common.sh"
S=/mnt/user-data/outputs/sis3/scripts
run() { # label schema mode duration [env...]
  local label=$1 schema=$2 mode=$3 dur=$4; shift 4
  psqlp -c "CHECKPOINT" >/dev/null
  env "$@" DURATION=$dur bash $S/run_pgbench.sh $label $schema $mode
  python3 $S/analyze.py $label $mode $dur | cut -c1-230
}
for v in v1 p31 p6; do
  W=write.sql; [ $v != v1 ] && W=write_part.sql
  echo "##### $v"
  CLIENTS=8 DURATION=45 bash $S/run_pgbench.sh warm_$v $v reads >/dev/null
  run ${v}_nfr   $v mixed  90 RATE=1050 CLIENTS=16 WRITE_SCRIPT=$W
  run ${v}_peak  $v mixed  90 RATE=3150 CLIENTS=16 WRITE_SCRIPT=$W
  run ${v}_sat_reads  $v reads  45 CLIENTS=16
  run ${v}_sat_writes $v writes 45 CLIENTS=16 WRITE_SCRIPT=$W
done
echo "##### v0"
run v0_sat_reads  v0 reads  60 CLIENTS=16
run v0_sat_writes v0 writes 60 CLIENTS=16
run v0_nfr        v0 mixed  40 RATE=1050 CLIENTS=16
echo ALL_DONE
