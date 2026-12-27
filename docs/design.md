# pg_config_risk: design note

**Status: approved 2026-10-26. v0.1.0 live fixture verified on PostgreSQL 14 to 19, 2026-11-16.**
**Evidence: the live clean, risky, checksums-off and invalid-start fixture passed on PostgreSQL 14 to 19.**

It replaces the 2026-10-22 draft where it differs: `pg_read_all_settings` hides only the source
file, not the value; `wal_level` cannot be in the risky state on a running server; and cluster-wide
settings are separated from session-settable ones.

## The question

**Which setting is putting my data at risk?**

A small, certain tool: a fixed list of settings whose current value makes data loss, unrecoverable or
silent corruption, or the loss of a protection mechanism possible. Each finding gives the value, the
consequence, a PostgreSQL documentation citation, and the one statement or procedure that changes it,
with the reload or restart need stated. It gives **no tuning advice** and has **no configurable
thresholds**. "This value risks X" is the claim; "this value is wrong for your workload" is not.

## Detect, Diagnose, Act, Review

| Step | What it does |
|---|---|
| **Diagnose** | `config_risk()` returns one row per risky setting, worst first: setting, value, source, pending_restart, level, risk, evidence section, change kind, fix, caveat. `config_risk_text()` returns one sentence per row and zero rows when nothing is risky. |
| **Act** | `config_risk_command()` returns the `ALTER SYSTEM` statement, or the offline procedure where SQL cannot change the setting, with the cost: a reload for new sessions only, a restart, a full offline cluster scan, or an autovacuum or archiving catch-up. It prints; it never runs a statement or restarts anything. The archive target is a placeholder and is not marked runnable until an operator chooses one. |
| **Detect** | `config_risk_notify()` sends `alerting` on the family contract when a setting becomes risky; `config_risk_notify_resolved()` sends `cleared`. Subject is the setting name, e.g. `setting fsync`. v0 has no escalation: the findings are binary, so `level` is 1 and `previous_level` is null. |
| **Review** | `config_risk_sample()` records the risky set and its sources in `config_risk_history`, with one `config_risk_snapshot` header per sample; `config_risk_prune()` removes old samples. A clean sample records `clean = true` in the header with no history rows, so "already risky at install" differs from "became risky later". |

The documented retention is **30 days of samples**. The extension never prunes itself. Schedule `SELECT config_risk_prune('30 days');` daily with a role that has `SELECT (sampled_at)` and `DELETE` on both history tables; otherwise the history grows without bound. The prune role can read only `sampled_at`, not the other history columns.

## The fixed v0 list

A setting is a finding only at the value shown. Settings absent on a major are absent from the list.
Levels are ordered: **corruption** (data loss or corruption possible), **durability** (recent commits
can be lost, no corruption), **protection** (a detection, cleanup or recovery mechanism is disabled).

| Setting | Risky value | Level | Why (documentation section) | Change | Verified |
|---|---|---|---|---|---|
| `fsync` | `off` | corruption | A crash can leave the cluster unrecoverable; good hardware is not enough (WAL 19.5.1) | reload, then force dirty buffers to disk | 14-19 |
| `full_page_writes` | `off` | corruption | A system failure can cause unrecoverable or silent corruption (WAL 19.5.1) | reload | 14-19 |
| `zero_damaged_pages` | `on` | corruption | A damaged page is zeroed in memory, destroying all rows on it (Developer 19.17) | reload, then recreate the relation | 14-19 |
| `ignore_checksum_failure` | `on` | corruption | A checksum failure is ignored, hiding or propagating corruption (Developer 19.17) | reload | 14-19 |
| `ignore_invalid_pages` | `on` | corruption | Invalid WAL page references are ignored in recovery, hiding data loss (Developer 19.17) | restart | 14-19 |
| `synchronous_commit` | `off` | durability | Recent commits can be lost on a crash; the database stays consistent (WAL 19.5.1, 28.4) | reload; new sessions only | 14-19 |
| `data_checksums` | `off` | protection | I/O corruption is not detected (`initdb`, `pg_checksums`) | offline: clean shutdown, `pg_checksums --enable` | 14-19 |
| `autovacuum` | `off` | protection | Ordinary cleanup and analyze stop; only the wraparound emergency path remains (Vacuum 19.10.1) | reload | 14-19 |
| `track_counts` | `off` | protection | Autovacuum cannot work and activity statistics are not collected (Statistics 19.9.1) | reload | 14-19 |
| `archive_mode` | `on`, with `archive_command` and, on 15+, `archive_library` empty | protection | Archiving does nothing: no recoverable archive, and WAL accumulates (Continuous Archiving 25.3.1) | reload after setting one | 14-19 |

The **Verified** column is the evidence claimed here: 14 to 19. It was filled from the live
clean, risky and checksums-off cluster fixture; both majors passed every fixed-list case. **Verified
means the setting exists on that major with this context and this risky value; detection is tested
The PostgreSQL 15, 16, 17, 18 and 19.0 fixtures are recorded in the release checklist.

The documentation section numbers above are from the PostgreSQL 18 manual. They can move between
majors; stage 2 checks them against each major's manual before the note claims them there.

`wal_level` is read but is not a v0 finding on its own. Minimal WAL is crash-safe; the risky
combination (`minimal` with `archive_mode` on, a WAL sender, or a replication slot) is refused at
server start. A running server cannot be in it, so v0 says **not established** rather than inventing a
finding. The fixture proves the refusal.

## What it reads, and what it cannot see

It reads only `pg_settings` in the database where it is installed. These settings are cluster-wide, so
the answer is the same from any database; there is no fan-out and no table, file, log or operating
system read. `setting`, `source` and `pending_restart` are visible to any role. `sourcefile` and
`sourceline` are a later addition; v0.1 returns the source label (default, configuration file, command
line, role or session), not the file.

**Not established, and said so in the output:**

- **Whether storage makes `full_page_writes = off` safe.** The finding still fires, with the caveat
  that atomic 8 kB page writes would remove the torn-page risk and SQL cannot see that.
- **Which sessions override a session-settable setting.** `synchronous_commit`, `track_counts`,
  `zero_damaged_pages` and `ignore_checksum_failure` can be `SET` per session. `pg_settings` shows the
  reading session's value, not every session's. The row says "this session" when the source is a
  session or role override.
- **Whether a non-empty `archive_command` succeeds.** A missing command or library is reported; a
  failing one needs the server log or `pg_stat_archiver`, which is not read.
- **Whether checksums are present and valid on disk.** `data_checksums` says the feature is on; only
  the offline `pg_checksums --check` reads the files.
- **Whether a change is only pending.** `pending_restart` is shown, but the pending value is not:
  `pg_file_settings` is superuser-only and is not read in v0.
- **Whether the value is deliberate** (a throwaway cluster, a read-only clone, a managed service that
  will not let you change it). The wording is "this value risks X", never "this value is wrong".

## Grants

Installing needs a superuser for `CREATE EXTENSION`; the extension is not trusted. Reading needs no
special role: values, source and pending_restart are visible. Source file and line are a later
addition. Functions run with the caller's rights, never `SECURITY DEFINER`, so they show nothing
the caller cannot already read. A monitoring role gets `EXECUTE` on the readers and
`config_risk_command()`, `SELECT` on `config_risk_snapshot` and `config_risk_history`, and, only if it
samples, `INSERT, UPDATE` on the snapshot header plus `INSERT` on the history and `EXECUTE` on the
sampler and pruner. The prune role needs `SELECT (sampled_at)` and `DELETE` on both history tables;
it can read only `sampled_at`, not the other history columns. The reader and sampler roles also need
`EXECUTE` on the internal `config_risk_row(...)` seam
because `config_risk()` calls it with the caller's rights; the Act role needs `EXECUTE` on
`config_risk_command_row(...)`, and the alerter needs `config_risk()`/`config_risk_row()` plus
`SELECT, INSERT` or `SELECT, DELETE` on `config_risk_alert`. The matrix is tested with a role
with no grants (refused), one with the reader grants, and one sampler without
the internal row seam (refused with 42501).

## The fixture

One scratch PostgreSQL instance per major, 14 to 19.0,
removed by its exact name; no shared host cluster, no prune, no container it did not create. Two starts:

1. **Clean**: checksums on (default on 18; on 14 to 17 `initdb --data-checksums`), every setting safe.
   `config_risk()` must return zero rows.
2. **Risky**: cluster-wide settings are passed before the server starts, because they do not all take
   effect in a running session. Each setting is then restored and the finding must disappear. A separate
   instance initialized with `--no-data-checksums` covers the offline finding; a start with
   `wal_level = minimal` and `archive_mode = on` must refuse to start.

Session-settable settings are tested in two sessions: the reader reports its own value, and the other
session's `SET` is reported as not established, not as a server finding. Restart and reload needs are
tested by reading `pending_restart`, not by assuming them.

## The one risk

**False alarms for legitimate configurations.** A read-only clone can safely run with
`synchronous_commit = off`; a batch loader can deliberately run with `fsync = off`; a managed service
can refuse to change `data_checksums`. Mitigation: wording ("risks X", never "wrong"), source and a
"by design?" note on every row, and no automatic change. v0 has no ignore list; an acknowledged-risks
list is a later item only if a deployment asks.

## Out of scope

Tuning or performance advice; thresholds or ignore lists; changing a setting, restarting a server or
running `pg_checksums` for the user; configuration files, pending values, logs, `pg_stat_archiver` and
the filesystem; hardware, operating system and managed-service policy; settings outside the fixed list;
per-database fan-out and any cross-tool view; security settings, credentials, roles and backup
integrity. This tool reads settings, not data.

## Family contract

All objects are prefixed `config_risk_*`. There is no custom setting; if one is added it is
`config_risk.<setting>`.

**Optional sibling (not in 0.1.0).** `pg_limit_runway` 0.7.0 or later is the intended sibling. It
would add the current XID age, the wraparound limit and the projected date to the `autovacuum` and
`track_counts` setting rows through the documented `limit_runway_findings()` reader. The 0.1.0 SQL
does not read `pg_extension`, defines no expanded field and has no pair test, so the basic settings
report is the only report this release ships. This is a planned scalar field on the basic row, not
the cross-tool view the out-of-scope line declines.

When the expansion is implemented it follows the family's sibling cooperation contract: detection through
`pg_extension` by `extname`, the namespace from `extnamespace` joined to `pg_namespace`, and
`extversion` compared numerically with 0.7.0. The documented function is called read-only with the
caller's rights; no sibling table is read, nothing is written, and no sibling setting is changed. The
expanded states are `not installed`, `not supported`, `not established` and a measured value,
including zero. The suite must then run with `pg_limit_runway` installed, absent and older, on
PostgreSQL 14 to 19, and the pair joins the family stack when both are released.
