#!/usr/bin/env bash
# samples replication lag on the primary once per second until the file /tmp/lag_stop appears
source "$(dirname "$0")/pg_common.sh"
OUT=$1; echo "t,write_lag_ms,flush_lag_ms,replay_lag_ms,replay_lag_bytes" > $OUT
rm -f /tmp/lag_stop
while [ ! -f /tmp/lag_stop ]; do
  psqlp -Atc "select to_char(now(),'HH24:MI:SS'), coalesce(extract(epoch from write_lag)*1000,0)::int, coalesce(extract(epoch from flush_lag)*1000,0)::int, coalesce(extract(epoch from replay_lag)*1000,0)::int, pg_wal_lsn_diff(sent_lsn, replay_lsn)::bigint from pg_stat_replication" | tr '|' ',' >> $OUT
  sleep 1
done
