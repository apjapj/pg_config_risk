-- pg_limit_runway 0.6.0 stand-in: older than the 0.7.0 pg_config_risk supports. The real 0.6.0 has no
-- limit_runway_rate(); this one has it only to prove it is never called: calling it fails.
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
  RAISE EXCEPTION 'the pg_limit_runway 0.6.0 stand-in was called';
END;
$fn$;
REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_rate(text, text) FROM PUBLIC;
