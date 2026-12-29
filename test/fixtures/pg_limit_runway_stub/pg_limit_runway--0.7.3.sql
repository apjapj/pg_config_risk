-- pg_limit_runway 0.7.3 stand-in: limit_runway_rate() with the released signature, returning the
-- series a test puts in limit_runway_stub_rows (no row when the series is not there, as the real one
-- returns no row for a series never sampled). Setting limit_runway_stub.fail = 'on' makes it raise,
-- for the "not established" state.
CREATE TABLE @extschema@.limit_runway_stub_rows (
  kind        text NOT NULL,
  object      text NOT NULL,
  samples     bigint NOT NULL,
  rate_source text NOT NULL,
  until_date  timestamptz
);

-- Every call takes one value, so a test can count the calls.
CREATE SEQUENCE @extschema@.limit_runway_stub_calls;

CREATE FUNCTION @extschema@.limit_runway_rate(p_kind text, p_object text)
RETURNS TABLE (
  kind text, object text, samples bigint, epoch int, segment_start timestamptz,
  newest_at timestamptz, newest_position numeric, newest_limit numeric, rate_7d numeric,
  rate_24h numeric, rate_source text, disagree boolean, until_7d timestamptz,
  until_24h timestamptz, until_date timestamptz, average_gap interval
)
LANGUAGE plpgsql STABLE
AS $fn$
BEGIN
  IF coalesce(current_setting('limit_runway_stub.fail', true), '') = 'on' THEN
    RAISE EXCEPTION 'the pg_limit_runway stand-in failed on request';
  END IF;
  PERFORM nextval('@extschema@.limit_runway_stub_calls');
  RETURN QUERY
  SELECT s.kind, s.object, s.samples, 0, NULL::timestamptz, NULL::timestamptz, NULL::numeric,
         2147483648::numeric, NULL::numeric, NULL::numeric, s.rate_source, false,
         s.until_date, NULL::timestamptz, s.until_date, NULL::interval
    FROM @extschema@.limit_runway_stub_rows s
   WHERE s.kind = p_kind AND s.object = p_object;
END;
$fn$;
REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_rate(text, text) FROM PUBLIC;
