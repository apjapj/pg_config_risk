-- 01_uninstall.sql: after history and alert rows exist, DROP EXTENSION removes every extension
-- object. The extension is recreated so the CI runner can finish its normal teardown.
CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(4);

SET ignore_checksum_failure = on;

SELECT public.config_risk_sample(now());
SELECT public.config_risk_notify();

SELECT ok(
    (SELECT count(*) > 0 FROM public.config_risk_history),
    'the uninstall fixture has history rows'
);

SELECT ok(
    (SELECT count(*) > 0 FROM public.config_risk_alert),
    'the uninstall fixture has alert rows'
);

DROP EXTENSION pg_config_risk;

SELECT ok(
    to_regclass('public.config_risk_snapshot') IS NULL
    AND to_regclass('public.config_risk_history') IS NULL
    AND to_regclass('public.config_risk_alert') IS NULL,
    'DROP EXTENSION removes the tables and leaves no history or alert object'
);

SELECT ok(
    to_regprocedure('public.config_risk()') IS NULL
    AND to_regprocedure('public.config_risk_sample(timestamptz)') IS NULL
    AND to_regprocedure('public.config_risk_notify()') IS NULL,
    'DROP EXTENSION removes the functions'
);

CREATE EXTENSION pg_config_risk;
RESET ignore_checksum_failure;

SELECT * FROM finish();
