# pg_config_risk

**Which setting is putting my data at risk?**

Part of the pg_incident_watch family. Pure SQL, PostgreSQL 14 and later. Status: **0.1.0**, the first public release: Diagnose, Act, Detect and Review.

## What it does

The extension checks a fixed list of settings whose current value makes data loss, unrecoverable or
silent corruption, or the loss of a protection mechanism possible. Each row carries the value, the
consequence, a PostgreSQL documentation citation, and the one statement or procedure that changes it,
with the reload or restart need stated. It gives no tuning advice and has no configurable
thresholds.

The basic report is complete without any sibling. A `pg_limit_runway` expansion of the `autovacuum`
and `track_counts` rows is planned, not in 0.1.0: the shipped report never reads a sibling. The design
is in [docs/design.md](docs/design.md).

The Diagnose readers compare the fixed list in `pg_settings` and return only risky settings, worst
first. The grants matrix is in [INSTALL.md](INSTALL.md). A small install and uninstall script
pair is in `scripts/sql/`.

## PostgreSQL 13 and older

PostgreSQL 13 and older are not supported. On PostgreSQL 13.23 (2026-10-29), `CREATE EXTENSION
pg_config_risk` was observed working; that result is unsupported and not scored.

## Install

From PGXN:

```bash
pgxn install pg_config_risk
```

Or from a clone of this repository:

```bash
git clone <this repository>
cd pg_config_risk
sudo make install
```

```sql
CREATE EXTENSION pg_config_risk;
```

## Development

```bash
make lint              # database-free checks and the negative contract check
make prove             # pgTAP, against a database with the extension installed
make defects PG=18     # re-inject each recorded defect and require its test to fail
make bench-overhead    # the stated private-cluster fixture, with a self-check
make check-upgrade     # install, drop and reinstall at the current version
make check-uninstall   # DROP EXTENSION leaves no function or relation
./ci/job.sh 14         # a scratch server in Docker, on PostgreSQL 14
./ci/job.sh 18         # a scratch server in Docker, on PostgreSQL 18
```

Every release is tested on PostgreSQL 14, 15, 16, 17, 18 and 19.0, on a physical streaming
standby, and across a real `pg_upgrade` from 14 to 18 and from 18 to 19
(`scripts/check-pg-upgrade.sh`).
