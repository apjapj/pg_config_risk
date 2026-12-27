#!/usr/bin/env bash
# bench-overhead.sh: what one read of pg_config_risk costs, with the fixture stated.
#
# The fixture is a throwaway PostgreSQL cluster whose postgresql.conf sets the nine settings that
# cannot all be changed on a running server: fsync, full_page_writes, synchronous_commit,
# zero_damaged_pages, ignore_checksum_failure, ignore_invalid_pages, autovacuum, track_counts and
# archive_mode. The cluster is initialized with data checksums, so data_checksums is not a finding.
# The self-check requires all nine fixture findings before anything is timed.
#
# The script creates a private cluster and socket, starts it, installs the extension from the
# installed files, times config_risk(), config_risk_text() and config_risk_command() beside a
# hand-written pg_settings count, then stops and removes exactly its own directory. It never touches
# the job's server, another cluster, or a shared container.
#
# Usage:
#   ./scripts/bench-overhead.sh --force
#   ./scripts/bench-overhead.sh --repeat=10 --force
#
# Needs the extension files installed (make install) and a non-root user that can run initdb.
set -uo pipefail
cd "$(dirname "$0")/.."

repeat=20
force=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --repeat=*) repeat="${1#*=}" ;;
        --force)    force=1 ;;
        -h|--help)  sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
    esac
    shift
done
case "$repeat" in ''|*[!0-9]*) echo "repeat must be a positive integer" >&2; exit 2 ;; esac
[ "$repeat" -gt 0 ] || { echo "repeat must be a positive integer" >&2; exit 2; }

if [ "$force" -ne 1 ]; then
    echo "  This script starts a private PostgreSQL cluster from initdb. Pass --force to confirm." >&2
    exit 2
fi
if [ "$(id -u)" -eq 0 ]; then
    echo "  Run this as a non-root user; initdb refuses to run as root." >&2
    exit 2
fi

bindir=$(pg_config --bindir)
for tool in initdb pg_ctl psql; do
    [ -x "$bindir/$tool" ] || { echo "  $bindir/$tool is missing" >&2; exit 1; }
done
sharedir=$(pg_config --sharedir)
[ -f "$sharedir/extension/pg_config_risk.control" ] || {
    echo "  pg_config_risk is not installed in $sharedir; run make install first." >&2; exit 1; }
[ -f "$sharedir/extension/pg_config_risk--0.1.0.sql" ] || {
    echo "  pg_config_risk--0.1.0.sql is not installed in $sharedir; run make install first." >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/pg_config_risk-bench.XXXXXX")
data="$work/data"
sock="$work/socket"
mkdir "$sock"
cleanup() {
    if [ -f "$data/postmaster.pid" ]; then
        "$bindir/pg_ctl" -D "$data" -m immediate -w -t 30 stop >/dev/null 2>&1 || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT INT TERM

"$bindir/initdb" -D "$data" -A trust --no-locale -U postgres --data-checksums >/dev/null || exit 1
cat >> "$data/postgresql.conf" <<'CONF'
listen_addresses = ''
fsync = off
full_page_writes = off
synchronous_commit = off
zero_damaged_pages = on
ignore_checksum_failure = on
ignore_invalid_pages = on
autovacuum = off
track_counts = off
archive_mode = on
CONF
"$bindir/pg_ctl" -D "$data" -l "$work/server.log" \
    -o "-c unix_socket_directories=$sock" -w -t 60 start >/dev/null || {
    echo "  the benchmark cluster did not start; log follows" >&2
    cat "$work/server.log" >&2 2>/dev/null || true
    exit 1
}
psql_bench() { PGHOST="$sock" PGUSER=postgres PGDATABASE=postgres "$bindir/psql" -X -q -v ON_ERROR_STOP=1 "$@"; }
psql_bench -c 'CREATE EXTENSION pg_config_risk' >/dev/null || exit 1

findings=$(psql_bench -tAc 'SELECT count(*) FROM public.config_risk()')
if [ "${findings:-0}" -lt 9 ]; then
    echo "  fixture wrong: config_risk() returned ${findings:-?} of at least 9 fixture findings; refusing to time" >&2
    exit 1
fi
for s in fsync full_page_writes synchronous_commit zero_damaged_pages \
         ignore_checksum_failure ignore_invalid_pages autovacuum track_counts archive_mode; do
    n=$(psql_bench -tAc "SELECT count(*) FROM public.config_risk() WHERE setting = '$s'")
    [ "$n" = "1" ] || { echo "  fixture wrong: $s produced $n findings; refusing to time" >&2; exit 1; }
done

median_ms() {
    sort -n | awk '
        { a[NR] = $1 }
        END {
            if (NR == 0) { print "?"; exit }
            if (NR % 2) { printf "%.2f", a[(NR+1)/2] }
            else        { printf "%.2f", (a[NR/2] + a[NR/2+1]) / 2 }
        }'
}
time_sql() {
    sql=${1%;}
    tmp=$(mktemp)
    { echo '\timing on'; for _ in $(seq 1 "$repeat"); do printf '%s;\n' "$sql"; done; } \
        | psql_bench -A -t 2>/dev/null \
        | grep '^Time:' | sed 's/^Time: //; s/ ms$//' > "$tmp"
    n=$(wc -l < "$tmp")
    if [ "$n" -ne "$repeat" ]; then
        echo "  expected $repeat timings, got $n; refusing to report a median" >&2
        rm -f "$tmp"
        return 1
    fi
    median_ms < "$tmp"
    rm -f "$tmp"
}

version=$(psql_bench -tAc "SELECT current_setting('server_version')")
printf '\n  \033[1mpg_config_risk read-overhead benchmark\033[0m\n'
printf '  server %s, median of %s calls\n' "$version" "$repeat"
printf '  fixture: a private cluster with the nine restart/reload settings risky and checksums on\n\n'
reader=$(time_sql 'SELECT count(*) FROM public.config_risk()') || exit 1
text=$(time_sql 'SELECT count(*) FROM public.config_risk_text()') || exit 1
command=$(time_sql 'SELECT count(*) FROM public.config_risk_command()') || exit 1
baseline=$(time_sql 'SELECT count(*) FROM pg_catalog.pg_settings') || exit 1
printf '  config_risk()           %8s ms\n' "$reader"
printf '  config_risk_text()      %8s ms\n' "$text"
printf '  config_risk_command()   %8s ms\n' "$command"
printf '  pg_settings baseline    %8s ms\n' "$baseline"
