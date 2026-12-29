-- 03_search_path.sql: no function of the extension can be made to call another role's object.
--
-- An ordinary role that may create objects in the extension's schema (public on PostgreSQL 14 lets
-- every role do so; later majors need a grant, given here) plants functions and an operator named
-- like the built-ins the extension calls. A superuser then runs every reader, the sampler, the
-- pruner and the senders, with track_counts risky so the wraparound path runs. None of the planted
-- objects may be called: every function runs with search_path = pg_catalog, pg_temp and names the
-- extension's own objects by schema. Each planted object counts its calls in one sequence.
CREATE EXTENSION IF NOT EXISTS pgtap;

BEGIN;

SELECT plan(12);

SET LOCAL track_counts = off;

-- The sibling, so the wraparound path (version parse, array comparison) runs too.
DROP EXTENSION IF EXISTS pg_limit_runway;
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_available_extension_versions
              WHERE name = 'pg_limit_runway' AND version = '0.7.3') THEN
    CREATE EXTENSION pg_limit_runway VERSION '0.7.3' SCHEMA public;
  END IF;
END $$;

CREATE ROLE config_risk_planter NOLOGIN;
GRANT CREATE, USAGE ON SCHEMA public TO config_risk_planter;
SET LOCAL ROLE config_risk_planter;

CREATE SEQUENCE public.config_risk_planted_calls;
GRANT USAGE, SELECT ON SEQUENCE public.config_risk_planted_calls TO PUBLIC;

-- Exact-signature twins of built-ins. A polymorphic or VARIADIC "any" built-in (format, cardinality,
-- array <) loses to an exact match in any schema on the path; a same-signature one (btrim, now,
-- string_to_array) loses to an earlier schema.
CREATE FUNCTION public.btrim(text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_catalog.nextval('public.config_risk_planted_calls'); RETURN pg_catalog.btrim($1); END $$;
CREATE FUNCTION public.now() RETURNS timestamptz LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_catalog.nextval('public.config_risk_planted_calls'); RETURN pg_catalog.now(); END $$;
CREATE FUNCTION public.string_to_array(text, text) RETURNS text[] LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_catalog.nextval('public.config_risk_planted_calls'); RETURN pg_catalog.string_to_array($1, $2); END $$;
CREATE FUNCTION public.cardinality(integer[]) RETURNS integer LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_catalog.nextval('public.config_risk_planted_calls'); RETURN pg_catalog.cardinality($1); END $$;
CREATE FUNCTION public.format(text, text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_catalog.nextval('public.config_risk_planted_calls'); RETURN pg_catalog.format($1, $2); END $$;
CREATE FUNCTION public.format(text, text, text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_catalog.nextval('public.config_risk_planted_calls'); RETURN pg_catalog.format($1, $2, $3); END $$;
CREATE FUNCTION public.format(text, text, text, text, text, text, text, text, text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_catalog.nextval('public.config_risk_planted_calls');
      RETURN pg_catalog.format($1, $2, $3, $4, $5, $6, $7, $8, $9); END $$;
CREATE FUNCTION public.config_risk_planted_lt(integer[], integer[]) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_catalog.nextval('public.config_risk_planted_calls'); RETURN pg_catalog.array_lt($1, $2); END $$;
CREATE OPERATOR public.< (LEFTARG = integer[], RIGHTARG = integer[], FUNCTION = public.config_risk_planted_lt);

RESET ROLE;

CREATE FUNCTION pg_temp.planted_calls() RETURNS bigint LANGUAGE sql AS $$
  SELECT CASE WHEN is_called THEN last_value ELSE 0 END FROM public.config_risk_planted_calls
$$;

-- Each step reads the counter right before and right after the extension call, in plain SQL, so a
-- planted object reached by pgTAP itself is never charged to the extension.
CREATE TEMP TABLE planted (step text, calls bigint, ok boolean);
CREATE FUNCTION pg_temp.step(p_step text, p_sql text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE b bigint; r boolean;
BEGIN
  b := pg_temp.planted_calls();
  EXECUTE p_sql INTO r;
  INSERT INTO planted VALUES (p_step, pg_temp.planted_calls() - b, r);
END $$;

SELECT pg_temp.step('direct', $$SELECT public.btrim(' x ') || public.cardinality(ARRAY[1])::text = 'x1'$$);
SELECT pg_temp.step('config_risk', $$SELECT count(*) > 0 FROM config_risk()$$);
SELECT pg_temp.step('config_risk_text', $$SELECT count(*) > 0 FROM config_risk_text()$$);
SELECT pg_temp.step('config_risk_command', $$SELECT count(*) > 0 FROM config_risk_command()$$);
SELECT pg_temp.step('config_risk_row', $$SELECT setting = 'archive_mode' FROM config_risk_row('archive_mode', 'on', 'default', ' ', ' ')$$);
SELECT pg_temp.step('config_risk_sample', $$SELECT findings > 0 FROM config_risk_sample('2001-01-01 00:00+00')$$);
SELECT pg_temp.step('config_risk_notify', $$SELECT config_risk_notify() >= 0$$);
SELECT pg_temp.step('config_risk_notify_resolved', $$SELECT config_risk_notify_resolved() >= 0$$);
SELECT pg_temp.step('config_risk_prune', $$SELECT snapshots >= 1 FROM config_risk_prune('30 days')$$);

SELECT ok((SELECT ok AND calls = 2 FROM planted WHERE step = 'direct'),
          'the planted functions are reachable when named, and count their calls');
SELECT ok(
    NOT EXISTS (
        SELECT 1
          FROM pg_proc p
          JOIN pg_depend d ON d.objid = p.oid
                          AND d.classid = 'pg_proc'::regclass
                          AND d.refclassid = 'pg_extension'::regclass
          JOIN pg_extension e ON e.oid = d.refobjid
         WHERE e.extname = 'pg_config_risk'
           AND p.proconfig IS DISTINCT FROM ARRAY['search_path=pg_catalog, pg_temp']
    ),
    'every extension function runs with search_path = pg_catalog, pg_temp'
);
SELECT is((SELECT ok FROM planted WHERE step = 'config_risk'), true, 'config_risk() runs, track_counts risky');
SELECT is((SELECT calls FROM planted WHERE step = 'config_risk'), 0::bigint,
          'config_risk() and its wraparound lookup call no planted object');
SELECT is((SELECT calls FROM planted WHERE step = 'config_risk_text'), 0::bigint,
          'config_risk_text() calls no planted object');
SELECT is((SELECT calls FROM planted WHERE step = 'config_risk_command'), 0::bigint,
          'config_risk_command() calls no planted object');
SELECT is((SELECT calls FROM planted WHERE step = 'config_risk_row'), 0::bigint,
          'config_risk_row() reading a blank archive target calls no planted object');
SELECT is((SELECT calls FROM planted WHERE step = 'config_risk_sample'), 0::bigint,
          'config_risk_sample() calls no planted object');
SELECT is((SELECT sum(calls) FROM planted WHERE step IN ('config_risk_notify', 'config_risk_notify_resolved')), 0::numeric,
          'the senders call no planted object');
SELECT is((SELECT calls FROM planted WHERE step = 'config_risk_prune'), 0::bigint,
          'config_risk_prune() calls no planted object');
SELECT ok((SELECT bool_and(ok) FROM planted), 'every step ran and gave its expected answer');
SELECT ok(NOT (SELECT rolsuper FROM pg_roles WHERE rolname = 'config_risk_planter'),
          'the planting role is still an ordinary role');

SELECT * FROM finish();
ROLLBACK;
