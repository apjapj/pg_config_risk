# defects: re-injecting the bugs the tests already caught

Each pair here is one defect: `<id>.patch` reverses the fix against
`pg_config_risk--0.1.0.sql`, and `<id>.meta` names the test that must fail while the patch is
applied. `scripts/check-defects.sh` runs the named test on the pristine tree (the control, which must
pass) and on the patched tree (which must fail), then reports how many recorded defects are still
caught.

```
make defects PG=14
make defects PG=18
```

A defect the suite no longer catches is a regression: the command exits non-zero. A defect that
cannot run is reported and never counted as caught.

| id | found | test |
|---|---|---|
| `archive-library-ignored` | Stage 2 Diagnose review, 2026-11-07 | `test/01_config_risk.sql` |
| `durability-before-corruption` | Stage 2 Diagnose review, 2026-11-07 | `test/01_config_risk.sql` |
| `session-source-lost` | Stage 2 Diagnose review, 2026-11-07 | `test/01_config_risk.sql` |
| `checksums-command-not-runnable` | Stage 3 Act review, 2026-11-07 | `test/01_act.sql` |
