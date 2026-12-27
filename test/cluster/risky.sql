-- risky.sql: a real risky cluster. The values are in postgresql.conf, so pg_settings.source is the
-- configuration file. Checksums are on (initdb --data-checksums), so the expected set is the other
-- nine settings on every major; data_checksums is covered by checksums-off.sql.
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS pg_config_risk;

BEGIN;

SELECT plan(9);

SELECT is(
    (SELECT count(*)
       FROM (VALUES
         ('fsync', 'corruption'),
         ('full_page_writes', 'corruption'),
         ('zero_damaged_pages', 'corruption'),
         ('ignore_checksum_failure', 'corruption'),
         ('ignore_invalid_pages', 'corruption'),
         ('synchronous_commit', 'durability'),
         ('autovacuum', 'protection'),
         ('track_counts', 'protection'),
         ('archive_mode', 'protection')
       ) AS e(setting, level)
       JOIN public.config_risk() r USING (setting)
      WHERE r.level = e.level),
    9::bigint,
    'all nine risky values are findings at the documented level'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk()),
    9::bigint,
    'the risky cluster has exactly the nine findings'
);

WITH ranked AS (
    SELECT CASE level
             WHEN 'corruption' THEN 1
             WHEN 'durability' THEN 2
             WHEN 'protection' THEN 3
             ELSE 4
           END AS rank
      FROM public.config_risk()
), ordered AS (
    SELECT rank, lag(rank) OVER () AS previous FROM ranked
)
SELECT ok(
    (SELECT coalesce(bool_and(rank >= previous), true) FROM ordered WHERE previous IS NOT NULL),
    'findings are worst first'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_text()),
    9::bigint,
    'every finding has one text row'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_command()),
    9::bigint,
    'every finding has one printed command or procedure'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk() WHERE source = 'configuration file'),
    9::bigint,
    'every finding names the configuration file as its source'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk() WHERE setting = 'data_checksums'),
    0::bigint,
    'a cluster initialized with checksums has no data_checksums finding'
);

SELECT ok(
    (SELECT NOT runnable AND reason ILIKE '%placeholder%'
       FROM public.config_risk_command() WHERE setting = 'archive_mode'),
    'archive_mode keeps the documented non-runnable placeholder'
);

CREATE TEMP TABLE sample_risky AS
SELECT * FROM public.config_risk_sample();

SELECT ok(
    (SELECT NOT clean AND findings = 9 FROM sample_risky),
    'a risky sample records the nine findings and is not clean'
);

SELECT * FROM finish();
ROLLBACK;
