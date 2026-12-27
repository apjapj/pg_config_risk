-- clean.sql: a real clean cluster. Every setting is safe and checksums are on, so the reader and
-- the sampler must both say there is nothing to report. This replaces the old shortcut in
-- test/01_review.sql, which substituted config_risk() with an empty function inside a transaction.
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS pg_config_risk;

BEGIN;

SELECT plan(6);

SELECT is(
    (SELECT count(*) FROM public.config_risk()),
    0::bigint,
    'a clean cluster has no findings'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_text()),
    0::bigint,
    'a clean cluster has no text rows'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_command()),
    0::bigint,
    'a clean cluster prints no commands'
);

CREATE TEMP TABLE sample_clean AS
SELECT * FROM public.config_risk_sample();

SELECT is(
    (SELECT clean FROM sample_clean),
    true,
    'a clean sample is marked clean'
);

SELECT is(
    (SELECT findings FROM sample_clean),
    0,
    'a clean sample has no findings'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_history
      WHERE sampled_at = (SELECT sampled_at FROM sample_clean)),
    0::bigint,
    'a clean sample stores no history rows'
);

SELECT * FROM finish();
ROLLBACK;
