#!/usr/bin/env bash
# Usage: run_pgbench.sh <label> <schema> <mode> [options]
#   mode  mixed   : read mix (hit 874 / miss 47 / expired 29) + write 50   -> weights give 1,000 reads : 50 writes
#         reads   : read mix only
#         writes  : write only
# env: RATE (tps, open loop; empty = closed loop), CLIENTS, DURATION, PORT, WRITE_SCRIPT, EXTRA (more pgbench flags)
source "$(dirname "$0")/pg_common.sh"
LABEL=$1; SCHEMA=$2; MODE=$3
RATE=${RATE:-}; CLIENTS=${CLIENTS:-16}; DURATION=${DURATION:-60}; PORT=${PORT:-$PRIMARY_PORT}
WRITE_SCRIPT=${WRITE_SCRIPT:-write.sql}
OUT=/mnt/user-data/outputs/sis3/results/raw; mkdir -p $OUT
PB=/mnt/user-data/outputs/sis3/pgbench
case $MODE in
  mixed)  FILES="-f $PB/read_hit.sql@874 -f $PB/read_miss.sql@47 -f $PB/read_expired.sql@29 -f $PB/$WRITE_SCRIPT@50";;
  reads)  FILES="-f $PB/read_hit.sql@874 -f $PB/read_miss.sql@47 -f $PB/read_expired.sql@29";;
  writes) FILES="-f $PB/$WRITE_SCRIPT@1";;
esac
RFLAG=""; [ -n "$RATE" ] && RFLAG="-R $RATE"
rm -f $OUT/$LABEL.log* $OUT/$LABEL.txt
cd /tmp
OPTS="-c search_path=$SCHEMA,public"; [ -n "${NOOPTIONS:-}" ] && OPTS=""
as_pg env PGOPTIONS="$OPTS" $PGBIN/pgbench -n -M prepared -h ${HOST:-127.0.0.1} -p $PORT -c $CLIENTS -j 2 -T $DURATION $RFLAG -l --log-prefix=$OUT/$LABEL.log ${EXTRA:-} $FILES $DB > $OUT/$LABEL.txt 2>&1
chmod -R a+r $OUT 2>/dev/null
grep -E "tps|latency average|number of failed|schedule" $OUT/$LABEL.txt | tr '\n' ' '; echo
