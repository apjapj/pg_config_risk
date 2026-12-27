-- 01_alert.sql: onset, silence and clear for the fixed setting list, with one actual NOTIFY captured
-- by a listening dblink session. The settings are session settings and are reset at the end.
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS dblink;

SELECT plan(15);

DELETE FROM public.config_risk_alert;

DO $$
BEGIN
  BEGIN
    PERFORM dblink_disconnect('cr_listen');
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;
END $$;

SET ignore_checksum_failure = on;
SET synchronous_commit = off;

SELECT dblink_connect('cr_listen', 'dbname=' || current_database());
SELECT dblink_exec('cr_listen', 'LISTEN config_risk');

BEGIN;
CREATE TEMP TABLE alert_onset AS
SELECT public.config_risk_notify() AS raised;
COMMIT;

SELECT ok(
    (SELECT raised >= 1 FROM alert_onset),
    'the first call sends at least one onset'
);

SELECT is(
    (SELECT level FROM public.config_risk_alert
      WHERE setting = 'ignore_checksum_failure'),
    1,
    'the setting state is level 1'
);

-- dblink_get_notify() only returns what the listening backend has already processed. The onset is
-- sent asynchronously, so a single read can race the signal under load and see nothing. Poll for the
-- onset event for a bounded time instead of assuming it has arrived.
CREATE TEMP TABLE alert_payloads (notify_name text, be_pid integer, extra text);

DO $$
DECLARE
  attempt integer;
BEGIN
  FOR attempt IN 1..100 LOOP
    INSERT INTO alert_payloads SELECT * FROM dblink_get_notify('cr_listen');
    EXIT WHEN EXISTS (
      SELECT 1 FROM alert_payloads
       WHERE extra::jsonb ->> 'event' = 'alerting'
         AND extra::jsonb ->> 'setting' = 'ignore_checksum_failure'
    );
    PERFORM pg_sleep(0.05);
  END LOOP;
END $$;

SELECT ok(
    (SELECT count(*) >= 1 FROM alert_payloads),
    'the listening session receives the notification'
);

SELECT is(
    (SELECT extra::jsonb ->> 'event'
       FROM alert_payloads
      WHERE extra::jsonb ->> 'setting' = 'ignore_checksum_failure'),
    'alerting',
    'the received event is alerting'
);

SELECT ok(
    (SELECT (extra::jsonb ->> 'level')::int = 1
            AND (extra::jsonb ? 'previous_level')
            AND (extra::jsonb ->> 'previous_level') IS NULL
       FROM alert_payloads
      WHERE extra::jsonb ->> 'setting' = 'ignore_checksum_failure'),
    'the onset is level 1 with previous_level null'
);

SELECT is(
    (SELECT extra::jsonb ->> 'subject'
       FROM alert_payloads
      WHERE extra::jsonb ->> 'setting' = 'ignore_checksum_failure'),
    'setting ignore_checksum_failure',
    'the subject names the setting'
);

SELECT ok(
    (SELECT extra::jsonb ?& ARRAY[
                'tool', 'channel', 'event', 'subject', 'sampled_at', 'level',
                'previous_level', 'setting', 'value', 'source', 'risk_level']
            AND NOT (extra::jsonb ? 'query')
       FROM alert_payloads
      WHERE extra::jsonb ->> 'setting' = 'ignore_checksum_failure'),
    'the payload has the family keys and no query key'
);

SELECT is(
    public.config_risk_notify(),
    0::bigint,
    'a standing alert is not sent again'
);

RESET ignore_checksum_failure;
RESET synchronous_commit;

SELECT ok(
    public.config_risk_notify_resolved() >= 1,
    'the resolved call clears at least one alert'
);

-- dblink_get_notify() only returns what the listening backend has already processed. The clear is
-- sent asynchronously, so a single read can race the signal under load and see nothing. Poll for the
-- cleared event for a bounded time instead of assuming it has arrived.
CREATE TEMP TABLE alert_cleared (notify_name text, be_pid integer, extra text);

DO $$
DECLARE
  attempt integer;
BEGIN
  FOR attempt IN 1..100 LOOP
    INSERT INTO alert_cleared SELECT * FROM dblink_get_notify('cr_listen');
    EXIT WHEN EXISTS (
      SELECT 1 FROM alert_cleared WHERE extra::jsonb ->> 'event' = 'cleared'
    );
    PERFORM pg_sleep(0.05);
  END LOOP;
END $$;

SELECT ok(
    (SELECT count(*) >= 1 FROM alert_cleared),
    'the listening session receives the cleared notification'
);

SELECT is(
    (SELECT extra::jsonb ->> 'event'
       FROM alert_cleared
      WHERE extra::jsonb ->> 'setting' = 'ignore_checksum_failure'),
    'cleared',
    'the received clear event is cleared'
);

SELECT ok(
    (SELECT NOT (extra::jsonb ? 'previous_level')
            AND extra::jsonb ->> 'subject' = 'setting ignore_checksum_failure'
       FROM alert_cleared
      WHERE extra::jsonb ->> 'setting' = 'ignore_checksum_failure'),
    'the cleared payload omits previous_level and names the setting'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_alert
      WHERE setting = 'ignore_checksum_failure'),
    0::bigint,
    'the cleared setting is forgotten'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_alert
      WHERE setting = 'synchronous_commit'),
    0::bigint,
    'the second stopped setting is forgotten'
);

DELETE FROM public.config_risk_alert WHERE setting = 'ignore_checksum_failure';
SET ignore_checksum_failure = on;

CREATE ROLE config_risk_alerter_test;
GRANT USAGE ON SCHEMA public TO config_risk_alerter_test;
GRANT EXECUTE ON FUNCTION public.config_risk() TO config_risk_alerter_test;
GRANT EXECUTE ON FUNCTION public.config_risk_row(text, text, text, text, text) TO config_risk_alerter_test;
GRANT EXECUTE ON FUNCTION public.config_risk_notify() TO config_risk_alerter_test;
GRANT SELECT, INSERT ON public.config_risk_alert TO config_risk_alerter_test;

SET ROLE config_risk_alerter_test;

SELECT ok(
    public.config_risk_notify() >= 1,
    'the documented alerter role can send an onset'
);

RESET ROLE;
RESET ignore_checksum_failure;
DROP OWNED BY config_risk_alerter_test;
DROP ROLE config_risk_alerter_test;
DELETE FROM public.config_risk_alert;
SELECT dblink_disconnect('cr_listen');
DROP TABLE alert_cleared;
DROP TABLE alert_payloads;
DROP TABLE alert_onset;
