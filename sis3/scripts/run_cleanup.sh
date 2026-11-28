#!/usr/bin/env bash
# Experiment 4: cleanup of expired snippets while 1,000 reads/s are running. Usage: run_cleanup.sh <label> <schema> <strategy>
#   strategy: big_delete | batch_delete | drop_partitions
source "$(dirname "$0")/pg_common.sh"
S=/mnt/user-data/outputs/sis3/scripts; R=/mnt/user-data/outputs/sis3/results
LABEL=$1; SCHEMA=$2; STRATEGY=$3
case $STRATEGY in
  big_delete)      CMD="DELETE FROM $SCHEMA.snippets WHERE expires_at <= now();";;
  batch_delete)    CMD="DO \$\$ DECLARE n int; BEGIN LOOP DELETE FROM $SCHEMA.snippets WHERE paste_key IN (SELECT paste_key FROM $SCHEMA.snippets WHERE expires_at <= now() LIMIT 5000); GET DIAGNOSTICS n = ROW_COUNT; EXIT WHEN n = 0; COMMIT; PERFORM pg_sleep(0.02); END LOOP; END \$\$;";;
  drop_partitions) CMD="SELECT * FROM public.cleanup_partitions('$SCHEMA');";;
esac
psqlp -q -f /mnt/user-data/outputs/sis3/sql/cleanup_partitions.sql
psqlp -c "CHECKPOINT" >/dev/null
SIZE0=$(psqlp -Atc "select pg_total_relation_size('$SCHEMA.snippets')")
ROWS0=$(psqlp -Atc "select count(*) from $SCHEMA.snippets where expires_at <= now()")
# 60 s of reads at 1,000/s in the background, the cleanup starts after 20 s
( RATE=1000 CLIENTS=16 DURATION=60 bash $S/run_pgbench.sh $LABEL $SCHEMA reads >/dev/null ) &
sleep 20
LSN0=$(psqlp -Atc "select pg_current_wal_lsn()")
T0=$(date +%s.%N)
psqlp -Atc "$CMD" > /tmp/cleanup_out.txt 2>&1
T1=$(date +%s.%N)
WAL=$(psqlp -Atc "select pg_wal_lsn_diff(pg_current_wal_lsn(), '$LSN0')")
wait
SIZE1=$(psqlp -Atc "select pg_total_relation_size('$SCHEMA.snippets')")
ROWS1=$(psqlp -Atc "select count(*) from $SCHEMA.snippets where expires_at <= now()")
# cost of reclaiming the space afterwards
V0=$(date +%s.%N); psqlp -c "VACUUM $SCHEMA.snippets" >/dev/null 2>&1; V1=$(date +%s.%N)
SIZE2=$(psqlp -Atc "select pg_total_relation_size('$SCHEMA.snippets')")
python3 - <<PY
import csv, os
p="$R/cleanup.csv"; new=not os.path.exists(p)
row=dict(label="$LABEL", schema="$SCHEMA", strategy="$STRATEGY", expired_rows_before=$ROWS0, expired_rows_after=$ROWS1,
         cleanup_seconds=round($T1-$T0,3), wal_mb=round($WAL/1e6,1), size_mb_before=round($SIZE0/1e6), size_mb_after_cleanup=round($SIZE1/1e6),
         vacuum_seconds=round($V1-$V0,3), size_mb_after_vacuum=round($SIZE2/1e6))
w=csv.DictWriter(open(p,"a",newline=""),fieldnames=list(row)); 
if new: w.writeheader()
w.writerow(row); print(row)
PY
python3 $S/windows.py $LABEL $R/cleanup_windows.csv
