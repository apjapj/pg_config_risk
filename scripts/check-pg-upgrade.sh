#!/usr/bin/env bash
# check-pg-upgrade.sh <from-major> <to-major>: run a real pg_upgrade between the two majors in one
# image, with pg_config_risk installed before and exercised after.
#
# The merged pg-upgrade:<from>-<to> images carry both server sets and are the intended runner for
# this check. The script copies the extension files into both sharedirs, initializes two private
# clusters, writes sample/history/alert rows on the old major, runs pg_upgrade, starts the new major,
# and verifies the extension version, reader, history and alert rows survived. It then drops the
# extension and requires no config_risk function or relation to remain. It removes exactly its own
# work directory and stops only its own clusters. Run as root (it writes the image's extension
# sharedirs); initdb and pg_upgrade run as postgres.
set -euo pipefail
from=${1:?usage: check-pg-upgrade.sh <from-major> <to-major>}
to=${2:?usage: check-pg-upgrade.sh <from-major> <to-major>}
case "$from$to" in ''|*[!0-9]*) echo "majors must be numeric" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "check-pg-upgrade.sh: run as root" >&2; exit 2; }
[ -x "/usr/lib/postgresql/$from/bin/initdb" ] || { echo "missing PostgreSQL $from binaries" >&2; exit 2; }
[ -x "/usr/lib/postgresql/$to/bin/initdb" ] || { echo "missing PostgreSQL $to binaries" >&2; exit 2; }

oldbin=/usr/lib/postgresql/$from/bin
newbin=/usr/lib/postgresql/$to/bin
oldshare=$($oldbin/pg_config --sharedir)/extension
newshare=$($newbin/pg_config --sharedir)/extension
work=$(mktemp -d /tmp/pg_config_risk-pgupgrade.XXXXXX)
chown postgres:postgres "$work"
old="$work/old"
new="$work/new"
sock="$work/socket"
mkdir "$sock"; chown postgres:postgres "$sock"
cleanup() {
    [ -f "$old/postmaster.pid" ] && runuser -u postgres -- "$oldbin/pg_ctl" -D "$old" -m immediate -w -t 30 stop >/dev/null 2>&1 || true
    [ -f "$new/postmaster.pid" ] && runuser -u postgres -- "$newbin/pg_ctl" -D "$new" -m immediate -w -t 30 stop >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT INT TERM

version=$(sed -n "s/^default_version[[:space:]]*=[[:space:]]*'\([^']*\)'.*/\1/p" pg_config_risk.control | head -1)
[ -n "$version" ] || { echo "no default_version in pg_config_risk.control" >&2; exit 1; }
script="pg_config_risk--${version}.sql"
[ -f "$script" ] || { echo "$script is missing" >&2; exit 1; }
mkdir -p "$oldshare" "$newshare"
cp pg_config_risk.control "$script" "$oldshare/"
cp pg_config_risk.control "$script" "$newshare/"

runuser -u postgres -- "$oldbin/initdb" -D "$old" -A trust --no-locale -U postgres --data-checksums >/dev/null
runuser -u postgres -- "$newbin/initdb" -D "$new" -A trust --no-locale -U postgres --data-checksums >/dev/null
cat >> "$old/postgresql.conf" <<CONF
listen_addresses = ''
unix_socket_directories = '$sock'
port = 55433
archive_mode = on
CONF
cat >> "$new/postgresql.conf" <<CONF
listen_addresses = ''
unix_socket_directories = '$sock'
port = 55434
archive_mode = on
CONF

start_old() { runuser -u postgres -- "$oldbin/pg_ctl" -D "$old" -l "$work/old.log" -w -t 60 start >/dev/null; }
stop_old()  { runuser -u postgres -- "$oldbin/pg_ctl" -D "$old" -m fast -w -t 60 stop >/dev/null; }
start_new() { runuser -u postgres -- "$newbin/pg_ctl" -D "$new" -l "$work/new.log" -w -t 60 start >/dev/null; }
stop_new()  { runuser -u postgres -- "$newbin/pg_ctl" -D "$new" -m fast -w -t 60 stop >/dev/null; }
psql_old() { runuser -u postgres -- "$oldbin/psql" -X -q -v ON_ERROR_STOP=1 -h "$sock" -p 55433 -U postgres -d postgres "$@"; }
psql_new() { runuser -u postgres -- "$newbin/psql" -X -q -v ON_ERROR_STOP=1 -h "$sock" -p 55434 -U postgres -d postgres "$@"; }

start_old
psql_old -c 'CREATE EXTENSION pg_config_risk' >/dev/null
psql_old -c 'SET ignore_checksum_failure = on; SELECT public.config_risk_sample(now()); SELECT public.config_risk_notify();' >/dev/null
old_version=$(psql_old -tAc "SELECT extversion FROM pg_extension WHERE extname = 'pg_config_risk'")
old_history=$(psql_old -tAc 'SELECT count(*) FROM public.config_risk_history')
old_alert=$(psql_old -tAc 'SELECT count(*) FROM public.config_risk_alert')
[ "$old_history" -gt 0 ] && [ "$old_alert" -gt 0 ] || { echo "old fixture has no history or alert rows" >&2; exit 1; }
stop_old

chown -R postgres:postgres "$work"
if ! (cd "$work" && runuser -u postgres -- env PGDATA="$new" "$newbin/pg_upgrade" \
        --old-bindir="$oldbin" --new-bindir="$newbin" \
        --old-datadir="$old" --new-datadir="$new" --socketdir="$sock" \
        --old-port=55433 --new-port=55434 >"$work/pg_upgrade.log" 2>&1); then
    echo "pg_upgrade failed; log follows" >&2
    cat "$work/pg_upgrade.log" >&2
    exit 1
fi
start_new
new_version=$(psql_new -tAc "SELECT extversion FROM pg_extension WHERE extname = 'pg_config_risk'")
[ "$new_version" = "$old_version" ] || { echo "extension version changed: $old_version -> $new_version" >&2; exit 1; }
[ "$(psql_new -tAc 'SELECT count(*) FROM public.config_risk()')" -gt 0 ] || { echo "config_risk() is empty after upgrade" >&2; exit 1; }
[ "$(psql_new -tAc 'SELECT count(*) FROM public.config_risk_history')" = "$old_history" ] || { echo "history rows changed across upgrade" >&2; exit 1; }
[ "$(psql_new -tAc 'SELECT count(*) FROM public.config_risk_alert')" = "$old_alert" ] || { echo "alert rows changed across upgrade" >&2; exit 1; }
psql_new -c 'DROP EXTENSION pg_config_risk' >/dev/null
left_funcs=$(psql_new -tAc "SELECT count(*) FROM pg_proc WHERE proname LIKE 'config_risk%'")
left_rels=$(psql_new -tAc "SELECT count(*) FROM pg_class WHERE relname LIKE 'config_risk%'")
[ "$left_funcs" = 0 ] && [ "$left_rels" = 0 ] || { echo "uninstall left $left_funcs function(s) and $left_rels relation(s)" >&2; exit 1; }
stop_new
echo "  pg_upgrade $from -> $to: extension $new_version, history $old_history, alert $old_alert, clean drop"
