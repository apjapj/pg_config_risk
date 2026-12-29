#!/usr/bin/env bash
# check-upgrade.sh [--local|--docker <container>]: the release path check. A first release has no
# previous version, so the check is install, drop, and reinstall at the same version. Once a second
# version exists, it installs the previous version and runs ALTER EXTENSION ... UPDATE. The
# extension files must already be installed (make install).
set -uo pipefail
cd "$(dirname "$0")/.."

mode=local
container=""
case "${1:-}" in
    --local) shift ;;
    --docker) mode=docker; container=${2:?usage: check-upgrade.sh [--local|--docker <container>]}; shift 2 ;;
    *) echo "usage: check-upgrade.sh [--local|--docker <container>]" >&2; exit 2 ;;
esac

run() {
    if [ "$mode" = docker ]; then
        docker exec -i -u postgres "$container" psql -X -q -v ON_ERROR_STOP=1 "$@"
    else
        psql -X -q -v ON_ERROR_STOP=1 "$@"
    fi
}

default_version=$(sed -n "s/^default_version[[:space:]]*=[[:space:]]*'\([^']*\)'.*/\1/p" pg_config_risk.control | head -1)
[ -n "$default_version" ] || { echo "check-upgrade.sh: no default_version in the control file" >&2; exit 1; }

previous=""
for f in pg_config_risk--*.sql; do
    [ -e "$f" ] || continue
    v=${f#pg_config_risk--}; v=${v%.sql}
    [ "$v" = "$default_version" ] && continue
    case "$v" in *--*) continue ;; esac
    previous=$v
done

# In a container only the default version's script was copied in; the update path needs the previous
# full script and the update script as well. Locally, make install has put every DATA file in place.
if [ "$mode" = docker ] && [ -n "$previous" ]; then
    sharedir=$(docker exec "$container" pg_config --sharedir)
    for f in pg_config_risk--*.sql; do
        docker cp "$f" "$container:$sharedir/extension/$f" >/dev/null || exit 1
    done
fi

db="pgd_upgrade_$$"
cleanup() { run -d postgres -c "DROP DATABASE IF EXISTS $db WITH (FORCE)" >/dev/null 2>&1 || true; }
trap cleanup EXIT

run -d postgres -c "DROP DATABASE IF EXISTS $db WITH (FORCE)" >/dev/null 2>&1 || true
run -d postgres -c "CREATE DATABASE $db" >/dev/null || exit 1

if [ -n "$previous" ]; then
    run -d "$db" -c "CREATE EXTENSION pg_config_risk VERSION '$previous'" >/dev/null || exit 1
    run -d "$db" -c "ALTER EXTENSION pg_config_risk UPDATE TO '$default_version'" >/dev/null || exit 1
    got=$(run -d "$db" -tAc "SELECT extversion FROM pg_extension WHERE extname = 'pg_config_risk'")
    [ "$got" = "$default_version" ] || { echo "upgrade left $got, expected $default_version" >&2; exit 1; }
    # The updated objects must be the fresh install's: every function's signature, result, body and
    # grants, and every table's columns.
    shape="SELECT string_agg(x, E'\\n' ORDER BY x) FROM (
             SELECT format('%s(%s) %s %s %s', p.proname, pg_get_function_identity_arguments(p.oid),
                           pg_get_function_result(p.oid), md5(p.prosrc), coalesce(p.proacl::text, '-')) AS x
               FROM pg_proc p JOIN pg_depend d ON d.objid = p.oid AND d.classid = 'pg_proc'::regclass
               JOIN pg_extension e ON e.oid = d.refobjid AND d.refclassid = 'pg_extension'::regclass
              WHERE e.extname = 'pg_config_risk'
             UNION ALL
             SELECT format('%s.%s %s', c.relname, a.attname, format_type(a.atttypid, a.atttypmod))
               FROM pg_class c JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
               JOIN pg_depend d ON d.objid = c.oid AND d.classid = 'pg_class'::regclass
               JOIN pg_extension e ON e.oid = d.refobjid AND d.refclassid = 'pg_extension'::regclass
              WHERE e.extname = 'pg_config_risk') s"
    updated=$(run -d "$db" -tAc "$shape")
    run -d postgres -c "DROP DATABASE IF EXISTS ${db}_fresh WITH (FORCE)" >/dev/null 2>&1 || true
    run -d postgres -c "CREATE DATABASE ${db}_fresh" >/dev/null || exit 1
    run -d "${db}_fresh" -c "CREATE EXTENSION pg_config_risk" >/dev/null || exit 1
    fresh=$(run -d "${db}_fresh" -tAc "$shape")
    run -d postgres -c "DROP DATABASE IF EXISTS ${db}_fresh WITH (FORCE)" >/dev/null 2>&1 || true
    if [ "$updated" != "$fresh" ]; then
        echo "the update to $default_version differs from a fresh install:" >&2
        diff <(printf '%s\n' "$fresh") <(printf '%s\n' "$updated") >&2
        exit 1
    fi
    echo "  upgraded $previous to $default_version; the objects match a fresh install"
else
    run -d "$db" -c "CREATE EXTENSION pg_config_risk" >/dev/null || exit 1
    run -d "$db" -c "DROP EXTENSION pg_config_risk" >/dev/null || exit 1
    run -d "$db" -c "CREATE EXTENSION pg_config_risk" >/dev/null || exit 1
    got=$(run -d "$db" -tAc "SELECT extversion FROM pg_extension WHERE extname = 'pg_config_risk'")
    [ "$got" = "$default_version" ] || { echo "reinstall left $got, expected $default_version" >&2; exit 1; }
    echo "  first release: install, drop and reinstall at $default_version"
fi
