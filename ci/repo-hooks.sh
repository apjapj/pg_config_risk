#!/usr/bin/env bash
# ci/repo-hooks.sh: pg_config_risk's repository-owned CI steps.
set -uo pipefail
phase=${1:?usage: repo-hooks.sh setup|checks}
mode=${PGREG_MODE:-runner}
cc=${PGREG_CONTAINER:-}
stub=test/fixtures/pg_limit_runway_stub
case "$phase" in
setup)
    # The pg_limit_runway test stand-in, so test/02_sibling.sql exercises the installed, older and
    # failing sibling. It never replaces a real pg_limit_runway (that one is then what the test reads),
    # and where the extension directory is not writable (the runner jobs run setup as postgres) it says
    # so and the stand-in parts of the test skip.
    if [ "$mode" = host ]; then
        dir=$(docker exec "$cc" pg_config --sharedir)/extension
        if docker exec "$cc" test -e "$dir/pg_limit_runway.control"; then
            echo "repo-hooks: a pg_limit_runway is already installed; the stand-in is not used"
        else
            for f in "$stub"/*; do docker cp "$f" "$cc:$dir/" >/dev/null || exit 1; done
            echo "repo-hooks: installed the pg_limit_runway test stand-in"
        fi
    else
        dir=$(pg_config --sharedir)/extension
        if [ -e "$dir/pg_limit_runway.control" ]; then
            echo "repo-hooks: a pg_limit_runway is already installed; the stand-in is not used"
        elif [ -w "$dir" ]; then
            cp "$stub"/* "$dir/" || exit 1
            echo "repo-hooks: installed the pg_limit_runway test stand-in"
        else
            echo "repo-hooks: $dir is not writable here; the stand-in parts of the sibling test skip"
        fi
    fi
    ;;
checks)
    # The shared contract forbids NOTIFY. The skeleton also promised no LISTEN/UNLISTEN, which the
    # contract has no key for, so keep that check here.
    fail=0
    for f in pg_config_risk--*.sql scripts/sql/*.sql; do
        [ -f "$f" ] || continue
        if grep -niE '^[[:space:]]*(listen|unlisten)[[:space:]]' "$f"; then
            echo "repo-hooks: $f contains a LISTEN or UNLISTEN" >&2
            fail=1
        fi
    done

    # The clean/risky cluster fixture runs on every supported major. The driver
    # makes its own scratch clusters with initdb; it never restarts the job's server and needs no
    # container of its own.
    if [ "$mode" = host ]; then
        major=$(docker exec "$cc" pg_config --version | sed -n 's/^PostgreSQL \([0-9][0-9]*\).*/\1/p')
    else
        major=$(pg_config --version | sed -n 's/^PostgreSQL \([0-9][0-9]*\).*/\1/p')
    fi
    case "$major" in
        14|15|16|17|18|19)
            if [ "$mode" = host ]; then
                docker cp test/cluster "$cc:/tmp/pg_config_risk-cluster" >/dev/null
                docker exec -u postgres "$cc" /tmp/pg_config_risk-cluster/run.sh "$major" || fail=1
                docker exec "$cc" rm -rf /tmp/pg_config_risk-cluster >/dev/null 2>&1 || true
            elif [ "$(id -u)" -eq 0 ]; then
                runuser -u postgres -- ./test/cluster/run.sh "$major" || fail=1
            else
                ./test/cluster/run.sh "$major" || fail=1
            fi
            ;;
        *)
            echo "repo-hooks: the cluster fixture has no branch for PG ${major:-unknown}"
            ;;
    esac

    # The release path: DROP EXTENSION leaves no object, and a first release installs, drops and
    # reinstalls at the same version. Both use fresh databases and never restart the job server.
    if [ "$mode" = host ]; then
        ./scripts/check-uninstall.sh --docker "$cc" || fail=1
        ./scripts/check-upgrade.sh --docker "$cc" || fail=1
    else
        ./scripts/check-uninstall.sh --local || fail=1
        ./scripts/check-upgrade.sh --local || fail=1
    fi
    exit "$fail"
    ;;
*) echo "repo-hooks: unknown phase $phase" >&2; exit 2 ;;
esac
