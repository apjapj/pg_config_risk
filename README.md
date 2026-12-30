# pg_config_risk

**Which setting is putting my data at risk?**

![Terminal output of pg_config_risk on PostgreSQL 18: fsync, synchronous_commit and autovacuum turned off, ranked corruption, durability and protection, each with the ALTER SYSTEM fix and what applying it takes.](https://github.com/apjapj/pg_incident_watch/raw/main/images/pg_config_risk.png)

Part of the pg_incident_watch family. Pure SQL, PostgreSQL 14 and later. Status: **0.2.0**: Diagnose, Act, Detect and Review, with the optional pg_limit_runway link.

## What it does

The extension checks a fixed list of settings whose current value makes data loss, unrecoverable or
silent corruption, or the loss of a protection mechanism possible. Each row carries the value, the
consequence, a PostgreSQL documentation citation, and the one statement or procedure that changes it,
with the reload or restart need stated. It gives no tuning advice and has no configurable
thresholds.

The basic report is complete without any sibling. Since 0.2.0, when
[pg_limit_runway](https://github.com/apjapj/pg_limit_runway) 0.7.0 or later is installed, the
`autovacuum` and `track_counts` rows also carry the wraparound runway: the transaction ID age of the
database nearest wraparound, the wraparound limit, and the projected wraparound date from that
extension's samples (`limit_runway_rate()`). The other rows, and both of those rows without the
sibling, are unchanged. The design is in [docs/design.md](docs/design.md).

`config_risk()` reads the fixed list from `pg_settings` and returns only the risky settings, worst
first; `config_risk_text()` says the same in sentences, and `config_risk_command()` returns the
statement or procedure for each, without running it. `config_risk_sample()` and
`config_risk_notify()` add history and alerts. The grants matrix is in [INSTALL.md](INSTALL.md). A small install and uninstall script
pair is in `scripts/sql/`.

## Quick start

```sql
CREATE EXTENSION pg_config_risk;
SELECT * FROM config_risk_text();      -- each risky setting, worst first, with its consequence
SELECT * FROM config_risk_command();   -- what changes each one, and whether it needs a reload or restart
```

A monitoring role needs the grants in [INSTALL.md](INSTALL.md); every function is revoked from
`PUBLIC`.

## PostgreSQL 13 and older

PostgreSQL 13 and older are not supported or tested. `CREATE EXTENSION
pg_config_risk` does not refuse them (on 13.23 it installed, 2026-10-29), but nothing it reports there
is checked.

## Install

From PGXN:

```bash
pgxn install pg_config_risk
```

Or from a clone of this repository:

```bash
git clone https://github.com/apjapj/pg_config_risk
cd pg_config_risk
sudo make install
```

```sql
CREATE EXTENSION pg_config_risk;
```

<!-- BEGIN family section: generated from scripts/family.toml by scripts/family-section.py; edit the list, not this text -->
## The family

pg_config_risk is one of a family of small, pure-SQL PostgreSQL extensions. Each one answers one question and installs on its own. Any combination can share a database. The family at the time of this release:

| Extension | Question it answers |
|---|---|
| [pg_lock_tree](https://github.com/apjapj/pg_lock_tree) | What is stuck right now? |
| [pg_bloat_cause](https://github.com/apjapj/pg_bloat_cause) | What is keeping dead rows from being cleaned up? |
| [pg_limit_runway](https://github.com/apjapj/pg_limit_runway) | Which hard limit will we hit next, and when? |
| [pg_migration_guard](https://github.com/apjapj/pg_migration_guard) | Will this change lock production? |
| **pg_config_risk** (this extension) | Which setting is putting my data at risk? |
| [pg_query_regress](https://github.com/apjapj/pg_query_regress) | What got slower since yesterday? |
| [pg_index_waste](https://github.com/apjapj/pg_index_waste) | Which indexes cost more than they give? |
| [pg_slow_cause](https://github.com/apjapj/pg_slow_cause) | What in this plan is making the query slow? |
| [pg_wal_pressure](https://github.com/apjapj/pg_wal_pressure) | Why is WAL piling up? |
| [pg_lag_cause](https://github.com/apjapj/pg_lag_cause) | Why is the standby behind? |

The current list, the shared alert format and the reference listener are in [pg_incident_watch](https://github.com/apjapj/pg_incident_watch). That repository also has the script that installs the extensions together in one database and runs their tests.
<!-- END family section -->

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
