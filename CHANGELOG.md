# pg_config_risk changes

## 0.1.0 - unreleased

The first public release.

- Diagnose: `config_risk()` returns the fixed risky settings, worst first; `config_risk_text()` returns one sentence per row and zero rows when clean. The internal `config_risk_row` seam carries the fixed rules, and no-`PUBLIC` grants are tested with a real role.
- Act: `config_risk_command()` prints one `ALTER SYSTEM` statement or offline procedure per finding, with cost and risk; it never runs anything. The archive target remains a non-runnable placeholder until an operator chooses it.
- Review: `config_risk_sample()` records a snapshot header and the risky set with sources; a clean sample has a marker and no history rows. `config_risk_prune()` removes old samples.
- Detect: `config_risk_notify()` sends the family `alerting` event on the `config_risk` channel and `config_risk_notify_resolved()` sends `cleared`; `config_risk_alert` stores the standing state. No escalation in v0; no query text is sent.
- Retention defaults to 30 days of samples; the extension does not schedule its own prune.

Security contact: security@slonik.vip.
