-- 01_act.sql: the Act command prints one command or offline procedure per finding, with cost and risk,
-- and never changes a setting. The row seam pins the two values a running cluster cannot be given.
CREATE EXTENSION IF NOT EXISTS pgtap;

BEGIN;

SELECT plan(12);

SELECT is(
    (SELECT command FROM public.config_risk_command_row('fsync', 'off', 'default')),
    'ALTER SYSTEM SET fsync = ''on'';',
    'fsync off gets the exact ALTER SYSTEM command'
);

SELECT is(
    (SELECT count(*)
       FROM (VALUES
         ('fsync', 'off'), ('full_page_writes', 'off'),
         ('zero_damaged_pages', 'on'), ('ignore_checksum_failure', 'on'),
         ('ignore_invalid_pages', 'on'), ('synchronous_commit', 'off'),
         ('data_checksums', 'off'), ('autovacuum', 'off'),
         ('track_counts', 'off'), ('archive_mode', 'on')
       ) AS c(setting, value)
       CROSS JOIN LATERAL public.config_risk_command_row(c.setting, c.value, 'default') r
      WHERE r.command IS NOT NULL),
    10::bigint,
    'all ten fixed findings have a printed command or procedure'
);

SELECT ok(
    (SELECT command = 'pg_checksums --enable'
            AND cost LIKE 'offline:%'
            AND runnable
       FROM public.config_risk_command_row('data_checksums', 'off', 'default')),
    'data_checksums gets the offline procedure and its scan cost'
);

SELECT ok(
    (SELECT NOT runnable AND reason LIKE 'the operator must choose%'
       FROM public.config_risk_command_row('archive_mode', 'on', 'default')),
    'archive_mode states that the operator must choose an archive target'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_command_row('not_a_setting', 'off', 'default')),
    0::bigint,
    'an unknown setting has no command'
);

SET LOCAL ignore_checksum_failure = on;
SET LOCAL synchronous_commit = off;

SELECT is(
    (SELECT command FROM public.config_risk_command()
      WHERE setting = 'ignore_checksum_failure'),
    'ALTER SYSTEM SET ignore_checksum_failure = ''off'';',
    'the live Act command names the current finding'
);

SELECT is(
    (SELECT command FROM public.config_risk_command()
      WHERE setting = 'synchronous_commit'),
    'ALTER SYSTEM SET synchronous_commit = ''on'';',
    'the live Act command covers the second finding'
);

SELECT is(
    current_setting('ignore_checksum_failure'),
    'on',
    'calling the Act command does not change the setting'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_command()),
    (SELECT count(*) FROM public.config_risk()),
    'the Act command returns one row per finding'
);

SELECT ok(
    NOT EXISTS (
        SELECT 1 FROM public.config_risk_command()
         WHERE command ILIKE '%ANALYZE%' OR command ILIKE '%VACUUM%'
    ),
    'the Act command never offers ANALYZE or VACUUM'
);

CREATE ROLE config_risk_act_test;
GRANT USAGE ON SCHEMA public TO config_risk_act_test;
GRANT EXECUTE ON FUNCTION public.config_risk() TO config_risk_act_test;
GRANT EXECUTE ON FUNCTION public.config_risk_text() TO config_risk_act_test;
GRANT EXECUTE ON FUNCTION public.config_risk_row(text, text, text, text, text) TO config_risk_act_test;
GRANT EXECUTE ON FUNCTION public.config_risk_command() TO config_risk_act_test;
GRANT EXECUTE ON FUNCTION public.config_risk_command_row(text, text, text) TO config_risk_act_test;

SET ROLE config_risk_act_test;

SELECT is(
    (SELECT command FROM public.config_risk_command()
      WHERE setting = 'ignore_checksum_failure'),
    'ALTER SYSTEM SET ignore_checksum_failure = ''off'';',
    'the documented Act role can call config_risk_command()'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_command()),
    (SELECT count(*) FROM public.config_risk()),
    'the documented Act role sees one command per finding'
);

RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
