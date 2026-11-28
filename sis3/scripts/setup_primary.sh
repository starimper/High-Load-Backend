#!/usr/bin/env bash
# Creates and starts the primary on CPU 0 (port 5433).
source "$(dirname "$0")/pg_common.sh"
set -euo pipefail
mkdir -p $BASE && chown postgres:postgres $BASE
rm -rf $PRIMARY_DIR
as_pg $PGBIN/initdb -D $PRIMARY_DIR --locale=C.utf8 -E UTF8 >/dev/null
cat "$(dirname "$0")/pg_tuning.conf" >> $PRIMARY_DIR/postgresql.conf
echo "port = $PRIMARY_PORT" >> $PRIMARY_DIR/postgresql.conf
echo "host replication all 127.0.0.1/32 trust" >> $PRIMARY_DIR/pg_hba.conf
taskset -c 0 runuser -u postgres -- $PGBIN/pg_ctl -D $PRIMARY_DIR -l $BASE/primary.log -w start >/dev/null
as_pg $PGBIN/createdb -h 127.0.0.1 -p $PRIMARY_PORT $DB
psqlp -c "CREATE EXTENSION pg_stat_statements;"
echo "primary ready on $PRIMARY_PORT (CPU 0)"
