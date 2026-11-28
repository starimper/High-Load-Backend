#!/usr/bin/env bash
source "$(dirname "$0")/pg_common.sh"
for v in "$@"; do
  for pass in 1 2; do   # first pass warms the cache, only the second is kept
    PGOPTIONS="-c search_path=$v,public" as_pg env PGOPTIONS="-c search_path=$v,public" $PGBIN/psql -X -q -h 127.0.0.1 -p ${PORT:-$PRIMARY_PORT} -d $DB -f /mnt/user-data/outputs/sis3/sql/explain.sql > /tmp/explain_$v.txt 2>&1
  done
  cp /tmp/explain_$v.txt /mnt/user-data/outputs/sis3/results/explain/${OUTPREFIX:-}$v.txt
  echo "explain $v done"
done
