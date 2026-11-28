#!/usr/bin/env bash
# Experiment 6: read replica (async streaming replication) on CPU 1, primary on CPU 0. Schema under test: $SCHEMA (default v1).
source "$(dirname "$0")/pg_common.sh"
S=/mnt/user-data/outputs/sis3/scripts; R=/mnt/user-data/outputs/sis3/results
SCHEMA=${SCHEMA:-v1}
WS=write.sql; [ "$SCHEMA" != v1 ] && WS=write_part.sql

echo "### setup replica"
[ -f $REPLICA_DIR/postmaster.pid ] && as_pg $PGBIN/pg_ctl -D $REPLICA_DIR -m fast stop >/dev/null 2>&1
rm -rf $REPLICA_DIR
as_pg $PGBIN/pg_basebackup -D $REPLICA_DIR -d "host=127.0.0.1 port=$PRIMARY_PORT user=postgres application_name=replica1" -R -X stream -c fast
echo "port = $REPLICA_PORT" >> $REPLICA_DIR/postgresql.conf
taskset -c 1 runuser -u postgres -- $PGBIN/pg_ctl -D $REPLICA_DIR -l $BASE/replica.log -w start >/dev/null
sleep 3
psqlp -Atc "select application_name, state, sync_state from pg_stat_replication"
psqlr -Atc "select pg_is_in_recovery()"

rr() { # label mode dur port clients [env...]  -> run + analyze
  local label=$1 mode=$2 dur=$3 port=$4; shift 4
  env "$@" PORT=$port DURATION=$dur bash $S/run_pgbench.sh $label $SCHEMA $mode >/dev/null
  python3 $S/analyze.py $label $mode $dur | cut -c1-220
}
echo "### warm both caches"
CLIENTS=8 PORT=$PRIMARY_PORT DURATION=30 bash $S/run_pgbench.sh warm_r1 $SCHEMA reads >/dev/null
CLIENTS=8 PORT=$REPLICA_PORT DURATION=45 bash $S/run_pgbench.sh warm_r2 $SCHEMA reads >/dev/null

echo "### R1 read scale-out: reads only, A = all on primary, C = half on primary + half on replica"
for rate in 4000 8000 12000 16000; do
  half=$((rate/2))
  psqlp -c "CHECKPOINT" >/dev/null
  rr rep_A_r$rate reads 40 $PRIMARY_PORT RATE=$rate CLIENTS=16
  ( rr rep_C_primary_r$rate reads 40 $PRIMARY_PORT RATE=$half CLIENTS=8 ) &
  ( rr rep_C_replica_r$rate reads 40 $REPLICA_PORT RATE=$half CLIENTS=8 ) &
  wait
done

echo "### R2 NFR peak (3,000 reads/s + 150 writes/s): A = one primary, B = reads on replica, writes on primary"
psqlp -c "CHECKPOINT" >/dev/null
rr rep_mixA_primary mixed 60 $PRIMARY_PORT RATE=3150 CLIENTS=16 WRITE_SCRIPT=$WS
psqlp -c "CHECKPOINT" >/dev/null
bash $S/lag_sampler.sh $R/lag_mixed.csv &
SAMP=$!
( rr rep_mixB_reads reads 60 $REPLICA_PORT RATE=3000 CLIENTS=16 ) &
( rr rep_mixB_writes writes 60 $PRIMARY_PORT RATE=150 CLIENTS=8 WRITE_SCRIPT=$WS ) &
wait %2 %3 2>/dev/null; touch /tmp/lag_stop; wait $SAMP 2>/dev/null

echo "### R3 replication lag under a write flood (writes only, closed loop) + stale reads"
bash $S/lag_sampler.sh $R/lag_flood.csv &
SAMP=$!
( rr rep_flood_writes writes 40 $PRIMARY_PORT CLIENTS=16 WRITE_SCRIPT=$WS ) &
sleep 5
/tmp/venv/bin/python $S/stale_read.py $SCHEMA stale_under_flood 1500
wait %2 2>/dev/null; touch /tmp/lag_stop; wait $SAMP 2>/dev/null
sleep 3
/tmp/venv/bin/python $S/stale_read.py $SCHEMA stale_idle 3000
( rr rep_light_writes writes 30 $PRIMARY_PORT RATE=150 CLIENTS=8 WRITE_SCRIPT=$WS ) &
sleep 3
/tmp/venv/bin/python $S/stale_read.py $SCHEMA stale_at_150_writes_per_s 2000
wait

echo "### R4 synchronous standby (SIS #1: primary + synchronous standby): cost for writes"
psqlp -c "CHECKPOINT" >/dev/null
rr sync_off_150 writes 40 $PRIMARY_PORT RATE=150 CLIENTS=8 WRITE_SCRIPT=$WS
rr sync_off_sat writes 30 $PRIMARY_PORT CLIENTS=16 WRITE_SCRIPT=$WS
psqlp -c "ALTER SYSTEM SET synchronous_standby_names = 'replica1'" -c "SELECT pg_reload_conf()" >/dev/null; sleep 2
psqlp -Atc "select sync_state from pg_stat_replication"
rr sync_on_150 writes 40 $PRIMARY_PORT RATE=150 CLIENTS=8 WRITE_SCRIPT=$WS
rr sync_on_sat writes 30 $PRIMARY_PORT CLIENTS=16 WRITE_SCRIPT=$WS
psqlp -c "ALTER SYSTEM RESET synchronous_standby_names" -c "SELECT pg_reload_conf()" >/dev/null
echo REPLICA_DONE
