-- 01_config_risk.sql: the fixed v0 list, the worst-first order, the session source, the text reader
-- and the documented reader role. The row helper is tested directly for the values a running cluster
-- cannot be given without a restart. The fixture rolls back.
CREATE EXTENSION IF NOT EXISTS pgtap;

BEGIN;

SELECT plan(24);

-- The install-level assertions that used to live in 00_install.sql. The template keeps 00 to
-- extension-level invariants; the stage's own object list, version pin and no-PUBLIC probe live here.
CREATE ROLE config_risk_no_grant;

SELECT is(
    (SELECT count(*)
       FROM (VALUES
         ('fsync', 'off', 'corruption'),
         ('full_page_writes', 'off', 'corruption'),
         ('zero_damaged_pages', 'on', 'corruption'),
         ('ignore_checksum_failure', 'on', 'corruption'),
         ('ignore_invalid_pages', 'on', 'corruption'),
         ('synchronous_commit', 'off', 'durability'),
         ('data_checksums', 'off', 'protection'),
         ('autovacuum', 'off', 'protection'),
         ('track_counts', 'off', 'protection'),
         ('archive_mode', 'on', 'protection')
       ) AS c(setting, value, level)
       CROSS JOIN LATERAL public.config_risk_row(c.setting, c.value, 'default') r
      WHERE r.setting = c.setting AND r.level = c.level),
    10::bigint,
    'all ten fixed risky values are classified at the documented level'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_row('fsync', 'on', 'default')),
    0::bigint,
    'a safe value produces no row'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_row('archive_mode', 'on', 'default', '', '')),
    1::bigint,
    'archive_mode on with both archive settings empty is a finding'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_row('archive_mode', 'on', 'default', 'cp %p %f', '')),
    0::bigint,
    'a non-empty archive_command removes the archive finding'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_row('archive_mode', 'on', 'default', '', 'pglz')),
    0::bigint,
    'a non-empty archive_library removes the archive finding'
);

SET LOCAL ignore_checksum_failure = on;
SET LOCAL synchronous_commit = off;

SELECT is(
    (SELECT count(*) FROM public.config_risk() WHERE setting = 'ignore_checksum_failure'),
    1::bigint,
    'the reader reports ignore_checksum_failure on'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk() WHERE setting = 'synchronous_commit'),
    1::bigint,
    'the reader reports synchronous_commit off'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk() WHERE setting = 'fsync'),
    0::bigint,
    'a safe fsync is not a finding'
);

SELECT is(
    (SELECT array_agg(level)
       FROM public.config_risk()
      WHERE setting IN ('ignore_checksum_failure', 'synchronous_commit')),
    ARRAY['corruption', 'durability']::text[],
    'the reader orders corruption before durability'
);

SELECT is(
    (SELECT source FROM public.config_risk() WHERE setting = 'synchronous_commit'),
    'session',
    'the source is the session that set it'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_text()),
    (SELECT count(*) FROM public.config_risk()),
    'the text reader emits one row for each finding'
);

SELECT ok(
    EXISTS (SELECT 1 FROM public.config_risk_text() WHERE config_risk_text LIKE 'synchronous_commit is off (%'),
    'the text reader names synchronous_commit and its value'
);

CREATE ROLE config_risk_reader_test;
GRANT USAGE ON SCHEMA public TO config_risk_reader_test;
GRANT EXECUTE ON FUNCTION public.config_risk() TO config_risk_reader_test;
GRANT EXECUTE ON FUNCTION public.config_risk_text() TO config_risk_reader_test;
GRANT EXECUTE ON FUNCTION public.config_risk_row(text, text, text, text, text) TO config_risk_reader_test;

SET ROLE config_risk_reader_test;

SELECT is(
    (SELECT count(*) FROM public.config_risk() WHERE setting = 'synchronous_commit'),
    1::bigint,
    'the documented reader role can call config_risk()'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_text()),
    (SELECT count(*) FROM public.config_risk()),
    'the documented reader role can call config_risk_text()'
);

RESET ROLE;


-- Moved from 00_install.sql: the stage's object list and the negative family contract.
SELECT is(
    (SELECT extversion FROM pg_extension WHERE extname = 'pg_config_risk'),
    '0.2.0',
    'the extension reports version 0.2.0'
);

SELECT ok(
    to_regprocedure('public.config_risk()') IS NOT NULL
    AND to_regprocedure('public.config_risk_text()') IS NOT NULL,
    'the Diagnose readers exist'
);

SELECT ok(
    to_regclass('public.config_risk_snapshot') IS NOT NULL
    AND to_regclass('public.config_risk_history') IS NOT NULL
    AND to_regclass('public.config_risk_alert') IS NOT NULL,
    'the Review and alert tables exist'
);

SELECT ok(
    to_regprocedure('public.config_risk_sample(timestamptz)') IS NOT NULL
    AND to_regprocedure('public.config_risk_prune(interval)') IS NOT NULL
    AND to_regprocedure('public.config_risk_notify()') IS NOT NULL
    AND to_regprocedure('public.config_risk_notify_resolved()') IS NOT NULL,
    'the Review and alert functions exist'
);

SELECT ok(
    NOT EXISTS (
        SELECT 1
          FROM pg_proc p
          JOIN pg_depend d ON d.objid = p.oid
                          AND d.classid = 'pg_proc'::regclass
                          AND d.refclassid = 'pg_extension'::regclass
          JOIN pg_extension e ON e.oid = d.refobjid
         WHERE e.extname = 'pg_config_risk'
           AND has_function_privilege('config_risk_no_grant', p.oid, 'EXECUTE')
    ),
    'no extension function is executable by a role with no grant'
);

SELECT ok(
    NOT EXISTS (
        SELECT 1
          FROM pg_class c
          JOIN pg_depend d ON d.objid = c.oid
                          AND d.classid = 'pg_class'::regclass
                          AND d.refclassid = 'pg_extension'::regclass
          JOIN pg_extension e ON e.oid = d.refobjid
         WHERE e.extname = 'pg_config_risk'
           AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
           AND (
                has_table_privilege('config_risk_no_grant', c.oid, 'SELECT')
             OR has_table_privilege('config_risk_no_grant', c.oid, 'INSERT')
             OR has_table_privilege('config_risk_no_grant', c.oid, 'UPDATE')
             OR has_table_privilege('config_risk_no_grant', c.oid, 'DELETE')
           )
    ),
    'no extension table is readable or writable by a role with no grant'
);

CREATE FUNCTION public.config_risk_probe()
RETURNS integer
LANGUAGE sql
AS 'SELECT 1';

SELECT ok(
    has_function_privilege(
        'config_risk_no_grant',
        'public.config_risk_probe()',
        'EXECUTE'),
    'a function with default PUBLIC EXECUTE reaches a role with no grant'
);

REVOKE EXECUTE ON FUNCTION public.config_risk_probe() FROM PUBLIC;

SELECT ok(
    NOT has_function_privilege(
        'config_risk_no_grant',
        'public.config_risk_probe()',
        'EXECUTE'),
    'revoking PUBLIC removes the default probe privilege'
);


SELECT ok(
    (SELECT bool_and(pending_restart IS NOT NULL)
       FROM public.config_risk()),
    'config_risk returns pending_restart for every finding'
);

CREATE ROLE config_risk_sampler_no_row;
GRANT USAGE ON SCHEMA public TO config_risk_sampler_no_row;
GRANT EXECUTE ON FUNCTION public.config_risk() TO config_risk_sampler_no_row;
GRANT EXECUTE ON FUNCTION public.config_risk_sample(timestamptz) TO config_risk_sampler_no_row;
GRANT SELECT, INSERT, UPDATE ON public.config_risk_snapshot TO config_risk_sampler_no_row;
GRANT SELECT, INSERT ON public.config_risk_history TO config_risk_sampler_no_row;

SET ROLE config_risk_sampler_no_row;
SELECT throws_ok(
    'SELECT * FROM public.config_risk_sample(now())',
    '42501',
    NULL,
    'a sampler without EXECUTE on config_risk_row is refused'
);
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
