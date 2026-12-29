-- 01_review.sql: the Stage 4 Review sampler, the history rows, prune and the documented sampler
-- role. The fixture rolls back. The clean marker needs a genuinely clean cluster and lives in
-- test/cluster/clean.sql.
CREATE EXTENSION IF NOT EXISTS pgtap;

BEGIN;

SELECT plan(15);

SET LOCAL ignore_checksum_failure = on;
SET LOCAL synchronous_commit = off;

CREATE TEMP TABLE sample_old AS
SELECT * FROM public.config_risk_sample(now() - interval '2 days');

SELECT ok(
    (SELECT findings >= 2 FROM sample_old),
    'a sample records the current risky set'
);

SELECT is(
    (SELECT clean FROM sample_old),
    false,
    'a sample with findings is not clean'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_history
      WHERE sampled_at = (SELECT sampled_at FROM sample_old)),
    (SELECT findings::bigint FROM sample_old),
    'the history has one row per finding'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_history
      WHERE setting = 'ignore_checksum_failure'),
    1::bigint,
    'the history names the risky setting'
);

SELECT is(
    (SELECT source FROM public.config_risk_history
      WHERE setting = 'ignore_checksum_failure'),
    'session',
    'the history records the source'
);

SELECT throws_ok(
    format('SELECT * FROM public.config_risk_sample(%L)',
           (SELECT sampled_at FROM sample_old)),
    '23505',
    NULL,
    'a duplicate sample time is refused'
);

SELECT throws_ok(
    'SELECT * FROM public.config_risk_prune(''-1 day'')',
    '22023',
    NULL,
    'a negative retention interval is refused'
);

SELECT throws_ok(
    'SELECT * FROM public.config_risk_prune(NULL)',
    '22023',
    NULL,
    'a null retention interval is refused'
);

CREATE TEMP TABLE sample_new AS
SELECT * FROM public.config_risk_sample(now());

SELECT is(
    (SELECT clean FROM sample_new),
    (SELECT findings = 0 FROM sample_new),
    'the clean marker agrees with the finding count'
);

SELECT is(
    (SELECT snapshots FROM public.config_risk_prune('1 day')),
    1::bigint,
    'prune removes the old sample'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_snapshot),
    1::bigint,
    'only the current sample remains'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_history
      WHERE sampled_at = (SELECT sampled_at FROM sample_old)),
    0::bigint,
    'the old history rows are removed'
);

CREATE ROLE config_risk_sampler_test;
GRANT USAGE ON SCHEMA public TO config_risk_sampler_test;
GRANT EXECUTE ON FUNCTION public.config_risk() TO config_risk_sampler_test;
GRANT EXECUTE ON FUNCTION public.config_risk_row(text, text, text, text, text) TO config_risk_sampler_test;
GRANT EXECUTE ON FUNCTION public.config_risk_sample(timestamptz) TO config_risk_sampler_test;
GRANT EXECUTE ON FUNCTION public.config_risk_prune(interval) TO config_risk_sampler_test;
GRANT SELECT, INSERT, UPDATE ON public.config_risk_snapshot TO config_risk_sampler_test;
GRANT SELECT, INSERT ON public.config_risk_history TO config_risk_sampler_test;
GRANT DELETE ON public.config_risk_snapshot TO config_risk_sampler_test;
GRANT DELETE ON public.config_risk_history TO config_risk_sampler_test;

SET ROLE config_risk_sampler_test;

SELECT is(
    (SELECT findings >= 0 FROM public.config_risk_sample(now() + interval '1 second')),
    true,
    'the documented sampler role can take a sample'
);

SELECT is(
    (SELECT snapshots FROM public.config_risk_prune('1 day')),
    0::bigint,
    'the documented sampler role can call prune'
);

RESET ROLE;

CREATE TEMP TABLE sample_month AS
SELECT * FROM public.config_risk_sample(now() - interval '31 days');

SELECT is(
    (SELECT snapshots FROM public.config_risk_prune()),
    1::bigint,
    'the default 30-day retention removes a 31-day-old sample'
);

SELECT * FROM finish();
ROLLBACK;
