-- grants.sql: the prune role needs SELECT (sampled_at) plus DELETE on both history tables.
-- It must not gain SELECT on any other history or snapshot column, or on the alert state.
CREATE EXTENSION IF NOT EXISTS pgtap;

BEGIN;

SELECT plan(14);

CREATE ROLE cr_sampler;
GRANT USAGE ON SCHEMA public TO cr_sampler;
GRANT EXECUTE ON FUNCTION public.config_risk() TO cr_sampler;
GRANT EXECUTE ON FUNCTION public.config_risk_row(text, text, text, text, text) TO cr_sampler;
GRANT EXECUTE ON FUNCTION public.config_risk_sample(timestamptz) TO cr_sampler;
GRANT SELECT, INSERT, UPDATE ON public.config_risk_snapshot TO cr_sampler;
GRANT SELECT, INSERT ON public.config_risk_history TO cr_sampler;

SET ignore_checksum_failure = on;
SET ROLE cr_sampler;
SELECT public.config_risk_sample(now() - interval '31 days');
SELECT public.config_risk_sample(now());
RESET ROLE;

CREATE ROLE cr_pruner;
GRANT USAGE ON SCHEMA public TO cr_pruner;
GRANT SELECT (sampled_at) ON public.config_risk_snapshot TO cr_pruner;
GRANT SELECT (sampled_at) ON public.config_risk_history TO cr_pruner;
GRANT DELETE ON public.config_risk_snapshot, public.config_risk_history TO cr_pruner;
GRANT EXECUTE ON FUNCTION public.config_risk_prune(interval) TO cr_pruner;

SELECT ok(
    has_column_privilege('cr_pruner', 'public.config_risk_snapshot', 'sampled_at', 'SELECT')
    AND has_column_privilege('cr_pruner', 'public.config_risk_history', 'sampled_at', 'SELECT'),
    'the prune role can read sampled_at on both history tables'
);

SELECT ok(
    NOT has_column_privilege('cr_pruner', 'public.config_risk_snapshot', 'findings', 'SELECT')
    AND NOT has_column_privilege('cr_pruner', 'public.config_risk_snapshot', 'clean', 'SELECT')
    AND NOT has_column_privilege('cr_pruner', 'public.config_risk_history', 'setting', 'SELECT')
    AND NOT has_column_privilege('cr_pruner', 'public.config_risk_history', 'value', 'SELECT')
    AND NOT has_column_privilege('cr_pruner', 'public.config_risk_history', 'source', 'SELECT')
    AND NOT has_column_privilege('cr_pruner', 'public.config_risk_history', 'level', 'SELECT'),
    'the prune role has no SELECT on the other history or snapshot columns'
);

SELECT ok(
    NOT has_table_privilege('cr_pruner', 'public.config_risk_snapshot', 'SELECT')
    AND NOT has_table_privilege('cr_pruner', 'public.config_risk_history', 'SELECT'),
    'the prune role has no table-level SELECT on either history table'
);

SELECT ok(
    NOT has_column_privilege('cr_pruner', 'public.config_risk_alert', 'setting', 'SELECT')
    AND NOT has_column_privilege('cr_pruner', 'public.config_risk_alert', 'value', 'SELECT'),
    'the prune role cannot read the alert state'
);

SELECT ok(
    has_table_privilege('cr_pruner', 'public.config_risk_snapshot', 'DELETE')
    AND has_table_privilege('cr_pruner', 'public.config_risk_history', 'DELETE'),
    'the prune role still has DELETE on both history tables'
);

SET ROLE cr_pruner;

SELECT is(
    (SELECT count(sampled_at) FROM public.config_risk_history),
    2::bigint,
    'the prune role can read the sampled_at column'
);

SELECT throws_ok(
    'SELECT setting FROM public.config_risk_history',
    '42501',
    NULL,
    'the prune role is refused the setting column'
);

SELECT throws_ok(
    'SELECT * FROM public.config_risk_history',
    '42501',
    NULL,
    'the prune role is refused a wildcard read of history'
);

SELECT throws_ok(
    'SELECT findings FROM public.config_risk_snapshot',
    '42501',
    NULL,
    'the prune role is refused the findings column'
);

SELECT throws_ok(
    'SELECT count(*) FROM public.config_risk_alert',
    '42501',
    NULL,
    'the prune role is refused the alert table'
);

SELECT is(
    (SELECT snapshots FROM public.config_risk_prune('30 days')),
    1::bigint,
    'the prune role can run the 30-day prune'
);

RESET ROLE;

SELECT is(
    (SELECT count(*) FROM public.config_risk_snapshot
      WHERE sampled_at < now() - interval '30 days'),
    0::bigint,
    'the 31-day-old sample is removed'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_snapshot
      WHERE sampled_at >= now() - interval '30 days'),
    1::bigint,
    'the current sample remains'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_history),
    1::bigint,
    'the pruned history leaves only the current sample'
);

SELECT * FROM finish();
ROLLBACK;
