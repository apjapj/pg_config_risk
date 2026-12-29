# pg_config_risk changes

## 0.2.0 - 2026-12-29

- Security fix: every function now runs with `search_path = pg_catalog, pg_temp`, and built-in
  functions and operators it uses are schema-qualified. Before this, an object created in a schema on
  the caller's path could be picked up in place of a built-in by these functions. The update from
  0.1.0 recreates every function, so existing installs get the fix with
  `ALTER EXTENSION pg_config_risk UPDATE`. `test/03_search_path.sql` checks this as an ordinary role
  on every supported major; recorded defect `extschema-first-search-path`.
- Optional pg_limit_runway link: when pg_limit_runway 0.7.0 or later is installed, the `autovacuum`
  and `track_counts` rows of `config_risk()` carry the wraparound runway in five new trailing columns,
  `runway_state`, `xid_age`, `wraparound_limit`, `wraparound_date` and `runway_detail`. The age is
  read from `pg_database`; the projected date comes from pg_limit_runway's documented
  `limit_runway_rate('xid', 'database <name>')`, called with the caller's rights. The runway is the
  database with the soonest date, else the highest age. The states are `not installed`,
  `not supported`, `not established` and `measured`. Every 0.1.0 column keeps its place and value,
  and every other row carries NULL. `config_risk_text()` adds the runway clause to those two
  sentences when the sibling is installed.
- Cost: the sibling is read only when one of those two rows is risky, once per `config_risk()` call,
  with one history lookup per database. With 2000 serial tables this is milliseconds;
  `limit_runway_findings()`, which runs every probe, took seconds there. `config_risk_sample()`,
  `config_risk_notify()` and `config_risk_notify_resolved()` read the row seam directly and never
  read the sibling. No new grant is needed; reading the sibling needs its own grants.
- Update from 0.1.0: `config_risk()` is dropped and recreated for its new return type. The update
  first refuses, with the list, if a view or other object depends on `config_risk()`; drop it,
  update, create it again. A grant on `config_risk()` is lost; once the update has recreated it, a
  `WARNING` prints the `GRANT` statements to run again. The update does not run them itself, so they
  stay ordinary grants that `pg_dump` keeps.
- Tests: `test/02_sibling.sql` runs the sibling absent, older, installed (never sampled, dated, one
  sample), failing and unreadable, counts the sibling calls, and checks that the sampler and senders
  make none. CI stand-in in `test/fixtures/pg_limit_runway_stub`. Recorded defects re-cut against
  the 0.2.0 script, plus `older-sibling-read`, `multixact-as-runway` and `sampler-pays-runway`.
  `check-upgrade.sh` runs the real update path in a container and compares the result with a fresh
  install.
- Template re-sync: the contract check skips update scripts for its required
  tables, channel and payload fields.

## 0.1.0 - 2026-12-27

The first public release.

- Diagnose: `config_risk()` returns the fixed risky settings, worst first; `config_risk_text()` returns one sentence per row and zero rows when clean. The internal `config_risk_row` seam carries the fixed rules, and no-`PUBLIC` grants are tested with a real role.
- Act: `config_risk_command()` prints one `ALTER SYSTEM` statement or offline procedure per finding, with cost and risk; it never runs anything. The archive target remains a non-runnable placeholder until an operator chooses it.
- Review: `config_risk_sample()` records a snapshot header and the risky set with sources; a clean sample has a marker and no history rows. `config_risk_prune()` removes old samples.
- Detect: `config_risk_notify()` sends the family `alerting` event on the `config_risk` channel and `config_risk_notify_resolved()` sends `cleared`; `config_risk_alert` stores the standing state. No escalation in v0; no query text is sent.
- Retention defaults to 30 days of samples; the extension does not schedule its own prune.

Security contact: security@slonik.vip.
