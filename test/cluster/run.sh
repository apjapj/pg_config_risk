#!/usr/bin/env bash
# test/cluster/run.sh <major>: the clean/risky cluster fixture.
#
# Creates short-lived clusters with initdb in private directories, each with its own unix socket,
# runs one pgTAP file against each, and removes exactly what it created. No containers, no shared
# cluster, no prune. Run as postgres.
#
# The extension and pgTAP come from the job's installed server installation (the shared extension
# directory is cluster-independent), so the job must have run make install or copied the release
# files before calling this. Settings that cannot be changed on a running server are written to the
# scratch cluster's postgresql.conf before the first start, not passed with pg_ctl -c: a command
# line -c outranks postgresql.auto.conf and would make the ALTER SYSTEM fix the tool prints inert.
set -euo pipefail

major=${1:?usage: run.sh <postgres major>}
case "$major" in
    ''|*[!0-9]*) echo "run.sh: the major must be numeric: $major" >&2; exit 2 ;;
esac
[ "$(id -u)" -ne 0 ] || { echo "run.sh: run as postgres, not root" >&2; exit 2; }

bindir=$(pg_config --bindir)
for tool in initdb pg_ctl psql; do
    [ -x "$bindir/$tool" ] || { echo "run.sh: $bindir/$tool is missing" >&2; exit 2; }
done
dir=$(cd "$(dirname "$0")" && pwd)

WORK=
fail=0
bad() { printf 'FAIL  %s\n' "$*" >&2; fail=1; }
note() { printf '%s\n' "$*"; }

cleanup() {
    if [ -n "$WORK" ]; then
        if [ -f "$WORK/data/postmaster.pid" ]; then
            "$bindir/pg_ctl" -D "$WORK/data" -m immediate -w -t 30 stop >/dev/null 2>&1 || true
        fi
        rm -rf "$WORK"
        WORK=
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

initdb_cluster() {  # <name> <initdb flags...>
    local name=$1; shift
    cleanup
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/pg_config_risk-fixture-${major}-${name}.XXXXXX")
    mkdir "$WORK/socket"
    "$bindir/initdb" -D "$WORK/data" -A trust --no-locale -U postgres "$@" >/dev/null
    cat >> "$WORK/data/postgresql.conf" <<CONF
listen_addresses = ''
unix_socket_directories = '$WORK/socket'
CONF
}

start_cluster() {
    "$bindir/pg_ctl" -D "$WORK/data" -l "$WORK/server.log" -w -t 60 start >/dev/null || {
        echo "run.sh: the scratch server did not start; log follows" >&2
        cat "$WORK/server.log" >&2 2>/dev/null || true
        return 1
    }
}

psql_cluster() {
    PGHOST="$WORK/socket" PGUSER=postgres PGDATABASE=postgres \
        "$bindir/psql" -X -v ON_ERROR_STOP=1 "$@"
}

run_sql() {  # <file>
    local out rc
    set +e
    out=$(psql_cluster -f "$dir/$1" 2>&1)
    rc=$?
    set -e
    printf '%s\n' "$out"
    [ "$rc" -eq 0 ] || { bad "$1 exited non-zero"; return 1; }
    case "$out" in
        *"not ok"*|*"Looks like you planned"*|*"Bad plan"*)
            bad "$1 failed an assertion"; return 1 ;;
    esac
}

# A session-settable value in another backend must not become a finding for this one; the caller's
# own SET must be reported. No dblink: a second psql backend touches a file after SET.
session_check() {
    local ready="$WORK/session-ready" bpid n
    {
        printf 'SET synchronous_commit = off;\n'
        printf '\\! touch %s\n' "$ready"
        printf 'SELECT pg_sleep(5);\n'
    } > "$WORK/session-b.sql"
    psql_cluster -q -f "$WORK/session-b.sql" >/dev/null 2>&1 &
    bpid=$!
    for _ in $(seq 1 100); do
        [ -e "$ready" ] && break
        sleep 0.1
    done
    if [ ! -e "$ready" ]; then
        bad "the second session did not reach its SET"
    else
        n=$(psql_cluster -tAc \
            "SELECT count(*) FROM public.config_risk() WHERE setting = 'synchronous_commit'")
        [ "$n" = 0 ] || bad "another session's synchronous_commit became a finding"
        # PGOPTIONS makes this the session's value from the first statement; a SET and the reader in
        # one simple-query message can be evaluated against the message's starting snapshot.
        n=$(PGOPTIONS='-c synchronous_commit=off' psql_cluster -tAc \
            "SELECT count(*) FROM public.config_risk() WHERE setting = 'synchronous_commit'")
        [ "$n" = 1 ] || bad "the caller's own synchronous_commit is not reported"
    fi
    wait "$bpid" 2>/dev/null || true
}

scenario_clean() {
    initdb_cluster clean --data-checksums
    note "clean: a cluster with checksums on and every setting safe"
    start_cluster || { bad "clean did not start"; return 1; }
    run_sql clean.sql || true
    run_sql grants.sql || true
    session_check
    cleanup
}

scenario_risky() {
    initdb_cluster risky --data-checksums
    cat >> "$WORK/data/postgresql.conf" <<'CONF'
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
    note "risky: the nine restart-only and reload-only values in postgresql.conf"
    start_cluster || { bad "risky did not start"; return 1; }
    run_sql risky.sql || true

    # Restore each finding with the fix the tool prints, then require the finding to disappear.
    # archive_mode is excluded: its printed fix is the documented non-runnable placeholder, and the
    # note says the archive settings stay empty. It must remain the only finding at the end.
    local settings s fix pending n
    settings=$(psql_cluster -tAc \
        "SELECT setting FROM public.config_risk() WHERE setting <> 'archive_mode' ORDER BY setting")
    for s in $settings; do
        fix=$(psql_cluster -tAc "SELECT fix FROM public.config_risk() WHERE setting = '$s'")
        case "$fix" in
            'ALTER SYSTEM SET '*) ;;
            *) bad "$s has no ALTER SYSTEM fix to run: $fix"; continue ;;
        esac
        psql_cluster -q -c "$fix" >/dev/null || { bad "the printed fix for $s failed"; continue; }
        psql_cluster -q -tAc "SELECT pg_reload_conf()" >/dev/null
        pending=$(psql_cluster -tAc "SELECT pending_restart FROM pg_settings WHERE name = '$s'")
        if [ "$pending" = "t" ]; then
            "$bindir/pg_ctl" -D "$WORK/data" -l "$WORK/server.log" -w -t 60 -m fast restart >/dev/null || {
                bad "the restart after the fix for $s failed"; continue; }
            pending=$(psql_cluster -tAc "SELECT pending_restart FROM pg_settings WHERE name = '$s'")
            [ "$pending" = "f" ] || bad "$s still reports pending_restart after the restart"
        fi
        n=$(psql_cluster -tAc "SELECT count(*) FROM public.config_risk() WHERE setting = '$s'")
        [ "$n" = 0 ] || bad "the finding for $s survived its printed fix"
    done
    local remaining
    remaining=$(psql_cluster -tAc "SELECT setting FROM public.config_risk()")
    [ "$remaining" = "archive_mode" ] || bad "expected only archive_mode to remain; got: $remaining"
    cleanup
}

scenario_checksums_off() {
    # Default checksums are off on 14 to 17 and on from 18, and --no-data-checksums does not exist
    # before 18. Omit the flag where off is the default, so the cluster is really off either way.
    case "$major" in
        14|15|16|17) initdb_cluster checksums-off ;;
        *)           initdb_cluster checksums-off --no-data-checksums ;;
    esac
    note "checksums-off: the offline finding on a cluster that cannot change it"
    start_cluster || { bad "checksums-off did not start"; return 1; }
    run_sql checksums-off.sql || true
    cleanup
}

scenario_invalid_start() {
    initdb_cluster invalid-start --data-checksums
    cat >> "$WORK/data/postgresql.conf" <<'CONF'
wal_level = minimal
archive_mode = on
CONF
    note "invalid-start: archive_mode=on must be refused at wal_level=minimal"
    if "$bindir/pg_ctl" -D "$WORK/data" -l "$WORK/server.log" -w -t 30 start >/dev/null 2>&1; then
        bad "the server started with wal_level=minimal and archive_mode=on"
        "$bindir/pg_ctl" -D "$WORK/data" -m immediate -w -t 30 stop >/dev/null 2>&1 || true
    else
        if ! grep -q 'FATAL' "$WORK/server.log"; then
            bad "the refusal is not a FATAL line in the server log"
            cat "$WORK/server.log" >&2 2>/dev/null || true
        fi
        if ! grep -q 'WAL archival cannot be enabled' "$WORK/server.log"; then
            bad "the server log does not contain the archive-mode refusal"
            cat "$WORK/server.log" >&2 2>/dev/null || true
        fi
        if ! grep -q 'wal_level' "$WORK/server.log"; then
            bad "the refusal does not name wal_level"
            cat "$WORK/server.log" >&2 2>/dev/null || true
        fi
    fi
    cleanup
}

case "$major" in
    14|15|16|17|18|19) ;;
    *) echo "run.sh: unsupported major: $major" >&2; exit 2 ;;
esac

scenario_clean || true
scenario_risky || true
scenario_checksums_off || true
scenario_invalid_start || true

if [ "$fail" -ne 0 ]; then
    echo "run.sh: the cluster fixture failed on PostgreSQL $major" >&2
    exit 1
fi
echo "run.sh: the cluster fixture passed on PostgreSQL $major"
