# Installing pg_config_risk

**For: whoever installs it and whoever grants a monitoring role access to it.**

## Requirements

| | |
|---|---|
| PostgreSQL | **14 or later.** |
| Preloaded libraries | None. Pure SQL, no restart. |
| Privileges to install | A superuser, for `CREATE EXTENSION`. |
| Reads | `pg_settings`; source file and line are not read in v0.1. |

## Install

```bash
git clone <this repository>
cd pg_config_risk
sudo make install
```

```sql
CREATE EXTENSION pg_config_risk;
```

The extension files must be on the server. Managed services that do not allow this are not promised.

## Alternative script pair

After `make install`, the same extension can be created or removed with:

```bash
psql -f scripts/sql/install.sql
psql -f scripts/sql/uninstall.sql
```

## Grants matrix

**Stage 4 has the Diagnose readers, the Act command, the Review tables, the sampler and the alert
senders.** The history and alert tables are present.

**Updating from 0.1.0.** `ALTER EXTENSION pg_config_risk UPDATE TO '0.2.0'` recreates
`config_risk()`, because its return type gained five columns.

- If a view or other object of yours depends on `config_risk()`, the update refuses before changing
  anything, names the objects and says what to do: drop them, update, create them again.
- A grant on `config_risk()` is lost. Once the update has recreated the function, it prints a
  `WARNING` with the `GRANT` statement for each role that had one; run them right after the update.
  Until then that role's `config_risk_text()` and `config_risk_command()` are refused too, since both
  read `config_risk()`. The sampler and the senders no longer read it, so they keep working. The
  update does not run the grants itself: a grant made inside an extension script counts as the
  extension's initial privilege, which `pg_dump` leaves out. No other grant changes.

| Object | Grant | Why | Without it |
|---|---|---|---|
| `CREATE EXTENSION` | superuser | installs the extension files | refused |
| `pg_read_all_settings` | planned for a later version | source file and line are not part of v0.1 | not applicable in v0.1 |
| `config_risk()`, `config_risk_text()` | `EXECUTE` to the monitoring role | the findings and their text | refused |
| `config_risk_row(...)` | `EXECUTE` to the monitoring role; internal | the row seam called by `config_risk()` | refused |
| pg_limit_runway's `limit_runway_rate(text, text)`, `SELECT` on its `limit_runway_history` and `USAGE` on its schema | to the monitoring role; optional, since 0.2.0 | the projected date in the wraparound runway on the `autovacuum` and `track_counts` rows | those rows say `not established` with the error; the report is otherwise unchanged |
| `config_risk_command()` | `EXECUTE` to the Act role | the printed command, cost and risk | refused |
| `config_risk_command_row(...)` | `EXECUTE` to the Act role; internal | the command seam called by `config_risk_command()` | refused |
| `config_risk()`, `config_risk_row(...)` | `EXECUTE` to the Act role; internal dependency | the command calls `config_risk()`, which calls the row seam | command refused |
| `config_risk_snapshot`, `config_risk_history`, `config_risk_alert` | no grant to `PUBLIC`; explicit `REVOKE ALL ... FROM PUBLIC` | only the named sampler, prune, monitoring and alerter roles read or write them | any role could read or alter the history or state |
| `config_risk_sample(timestamptz)` | `EXECUTE` to the sampler | records a sample | refused |
| `config_risk_row(...)` | `EXECUTE` to the sampler; internal | the sampler reads the row seam directly (since 0.2.0; 0.1.0 went through `config_risk()`) | sample refused |
| `config_risk_snapshot` | `SELECT, INSERT, UPDATE` to the sampler | checks for a duplicate time and writes the clean marker | refused |
| `config_risk_history` | `SELECT, INSERT` to the sampler | writes and reads the risky set | refused |
| `config_risk_snapshot`, `config_risk_history` | `SELECT (sampled_at)` and `DELETE` to the prune role | retention; `DELETE ... WHERE sampled_at` needs the column grant | prune refused; only `sampled_at` is readable, not the other columns |
| `config_risk_prune(interval)` | `EXECUTE` to the prune role | the scheduled retention call `config_risk_prune('30 days')` | prune refused |
| `config_risk_snapshot`, `config_risk_history` | `SELECT` to the monitoring role | review the history and the clean marker | report cannot read history |
| `config_risk_notify`, `config_risk_notify_resolved` | `EXECUTE` to the alerter | sends the family payloads | refused |
| `config_risk_row(...)` | `EXECUTE` to the alerter; internal dependency | the senders read the row seam directly (since 0.2.0; 0.1.0 went through `config_risk()`) | notify and resolved refused |
| `config_risk_alert` | `SELECT, INSERT` to the alerter; `SELECT, DELETE` for resolved | the standing alert state | refused |

No extension-owned table or function may be readable or writable by `PUBLIC`. The Stage 4 grant test asserts that default in the installed catalogs. Everything runs with the
caller's rights and nothing is `SECURITY DEFINER`. Every function pins `search_path = pg_catalog, pg_temp`, so objects in the caller's schemas cannot replace the built-ins it uses; installs from 0.1.0 get this through `ALTER EXTENSION pg_config_risk UPDATE`.

The prune role gets only `SELECT (sampled_at)` on the two history tables. It can read that column and
must not read `setting`, `value`, `source`, `level`, `findings`, `clean` or any alert column. The
fixture suite tests this exact boundary.

## Retention

The documented retention is **30 days of samples**. `config_risk_prune()` defaults to that value, but
the extension never prunes itself. Schedule:

```sql
SELECT config_risk_prune('30 days');
```

daily with a role that has `SELECT (sampled_at)` and `DELETE` on `config_risk_snapshot` and
`config_risk_history`. Without that schedule the history grows without bound. Deleted rows can remain in base backups, WAL and replicas.

## Uninstall

```sql
DROP EXTENSION pg_config_risk;
```

The history and alert state are removed by `DROP EXTENSION`; export them first if they are needed.

## What it never does

It never changes a setting, restarts a server or runs `pg_checksums`; never reads a configuration file,
log or filesystem; and never claims that a setting is wrong for a workload. It says "this value risks
X" and leaves the decision to a human.
