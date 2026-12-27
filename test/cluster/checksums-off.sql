-- checksums-off.sql: a real cluster initialized with --no-data-checksums. The offline finding is
-- the only one, and no ALTER SYSTEM statement can remove it.
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS pg_config_risk;

BEGIN;

SELECT plan(5);

SELECT is(
    (SELECT string_agg(setting, ',' ORDER BY setting) FROM public.config_risk()),
    'data_checksums',
    'the only finding is data_checksums'
);

SELECT is(
    (SELECT change_kind FROM public.config_risk() WHERE setting = 'data_checksums'),
    'offline: clean shutdown, then pg_checksums --enable',
    'the finding is offline, not a reload or restart'
);

SELECT is(
    (SELECT fix FROM public.config_risk() WHERE setting = 'data_checksums'),
    'pg_checksums --enable',
    'the fix is the offline procedure'
);

SELECT ok(
    (SELECT runnable FROM public.config_risk_command() WHERE setting = 'data_checksums'),
    'the offline procedure is marked runnable'
);

SELECT ok(
    (SELECT bool_and(command NOT ILIKE 'ALTER SYSTEM%')
       FROM public.config_risk_command()),
    'nothing claims an ALTER SYSTEM statement can change the checksum setting'
);

SELECT * FROM finish();
ROLLBACK;
