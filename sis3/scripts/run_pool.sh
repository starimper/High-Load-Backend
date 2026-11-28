#!/usr/bin/env bash
# Experiment 5: connection pooling. Uses schema $SCHEMA (default v1). Read mix, closed loop (every pgbench client = one connection).
source "$(dirname "$0")/pg_common.sh"
S=/mnt/user-data/outputs/sis3/scripts; R=/mnt/user-data/outputs/sis3/results
SCHEMA=${SCHEMA:-v1}; DUR=${DUR:-30}
cp $S/pgbouncer.ini /var/lib/sis3/pgbouncer.ini; cp $S/userlist.txt /var/lib/sis3/userlist.txt; chown postgres /var/lib/sis3/pgbouncer.ini /var/lib/sis3/userlist.txt
as_pg env PGOPTIONS="" $PGBIN/pg_ctl status -D $PRIMARY_DIR >/dev/null
psqlp -c "ALTER ROLE postgres IN DATABASE pastebin SET search_path = $SCHEMA, public" >/dev/null
[ -f /var/lib/sis3/pgbouncer.pid ] && kill $(cat /var/lib/sis3/pgbouncer.pid) 2>/dev/null; sleep 1
as_pg /usr/sbin/pgbouncer -d /var/lib/sis3/pgbouncer.ini; sleep 1
pool() { # label clients port extra-flags
  local label=$1 clients=$2 port=$3 extra=$4
  psqlp -c "CHECKPOINT" >/dev/null
  NOOPTIONS=1 CLIENTS=$clients DURATION=$DUR PORT=$port EXTRA="$extra" bash $S/run_pgbench.sh $label $SCHEMA reads
  python3 $S/analyze.py $label reads $DUR | cut -c1-200
}
if [ -z "$SKIP_AB" ]; then
echo "### A: direct connections, one persistent connection per client (what an app-side pool does), pool size = clients"
NOOPTIONS=1 CLIENTS=8 DURATION=20 PORT=$PRIMARY_PORT bash $S/run_pgbench.sh warm_pool $SCHEMA reads >/dev/null
for c in 1 2 4 8 16 32 64 128 256; do pool pool_direct_c$c $c $PRIMARY_PORT ""; done
echo "### B: no pool at all: a new connection for every request (-C), direct"
for c in 16 64; do pool nopool_direct_c$c $c $PRIMARY_PORT "-C"; done
fi
echo "### C: PgBouncer (transaction pooling, 16 server connections): many clients share few connections"
for c in 16 64 256 512; do pool bouncer_c$c $c $BOUNCER_PORT ""; done
echo "### D: new connection per request, but through PgBouncer"
for c in 16 64; do pool nopool_bouncer_c$c $c $BOUNCER_PORT "-C"; done
psqlp -c "ALTER ROLE postgres IN DATABASE pastebin RESET search_path" >/dev/null
echo POOL_DONE
