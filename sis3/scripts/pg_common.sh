#!/usr/bin/env bash
# Shared settings for the SIS #3 experiment (PostgreSQL 16 from Ubuntu packages).
export PGBIN=/usr/lib/postgresql/16/bin
export BASE=/var/lib/sis3
export PRIMARY_DIR=$BASE/primary
export REPLICA_DIR=$BASE/replica
export PRIMARY_PORT=5433
export REPLICA_PORT=5434
export BOUNCER_PORT=6432
export DB=pastebin
export PGHOST=127.0.0.1
as_pg() { runuser -u postgres -- "$@"; }
psqlp() { as_pg "$PGBIN/psql" -X -q -h 127.0.0.1 -p $PRIMARY_PORT -d ${DB} "$@"; }
psqlr() { as_pg "$PGBIN/psql" -X -q -h 127.0.0.1 -p $REPLICA_PORT -d ${DB} "$@"; }
