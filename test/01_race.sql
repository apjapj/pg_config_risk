-- 01_race.sql: two sessions reach the same setting onset at once. The unique setting key plus
-- INSERT ... ON CONFLICT DO NOTHING must leave one alert row and make the losing sender silent.
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS dblink;

SELECT plan(4);

DELETE FROM public.config_risk_alert;

DO $$
BEGIN
  BEGIN
    PERFORM dblink_disconnect('cr_race_a');
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;
  BEGIN
    PERFORM dblink_disconnect('cr_race_b');
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;
END $$;

SELECT dblink_connect('cr_race_a', 'dbname=' || current_database());
SELECT dblink_connect('cr_race_b', 'dbname=' || current_database() || ' application_name=cr_race_b');
SELECT dblink_exec('cr_race_a', 'SET ignore_checksum_failure = on');
SELECT dblink_exec('cr_race_b', 'SET ignore_checksum_failure = on');

SELECT dblink_exec('cr_race_a', 'BEGIN');
SELECT dblink_exec('cr_race_b', 'BEGIN');

CREATE TEMP TABLE race_a AS
SELECT * FROM dblink('cr_race_a', 'SELECT public.config_risk_notify()') AS t(raised bigint);

SELECT dblink_send_query('cr_race_b', 'SELECT public.config_risk_notify()');

DO $$
DECLARE
  b_pid int;
  blocked boolean := false;
  state_seen text;
BEGIN
  SELECT pid INTO b_pid
    FROM pg_stat_activity
   WHERE application_name = 'cr_race_b';

  IF b_pid IS NULL THEN
    RAISE EXCEPTION 'the second notify session did not appear in pg_stat_activity';
  END IF;

  -- Poll the actual lock wait, not only the activity snapshot. The second
  -- call can be between statements for a short time under CI load; 60
  -- seconds is deliberately generous for the unique-setting-key wait.
  FOR attempt IN 1..600 LOOP
    IF EXISTS (
      SELECT 1
        FROM pg_locks l
        JOIN pg_stat_activity a ON a.pid = l.pid
       WHERE l.pid = b_pid
         AND NOT l.granted
         AND a.wait_event_type = 'Lock'
    ) AND cardinality(pg_blocking_pids(b_pid)) > 0 THEN
      blocked := true;
      EXIT;
    END IF;
    PERFORM pg_sleep(0.1);
  END LOOP;

  IF NOT blocked THEN
    SELECT format(
             'pid=%s state=%s wait_event_type=%s wait_event=%s locks=[%s] blockers=%s',
             b_pid,
             (SELECT state FROM pg_stat_activity WHERE pid = b_pid),
             (SELECT wait_event_type FROM pg_stat_activity WHERE pid = b_pid),
             (SELECT wait_event FROM pg_stat_activity WHERE pid = b_pid),
             COALESCE((
               SELECT string_agg(format('%s/%s granted=%s', locktype, mode, granted), ', ' ORDER BY locktype, mode)
                 FROM pg_locks WHERE pid = b_pid
             ), 'none'),
             COALESCE((
               SELECT string_agg(pid::text, ',')
                 FROM unnest(pg_blocking_pids(b_pid)) AS pid
             ), 'none')
           )
      INTO state_seen;
    RAISE EXCEPTION 'the second notify did not block on the unique setting key after 60s: %', state_seen;
  END IF;
END $$;

SELECT dblink_exec('cr_race_a', 'COMMIT');

CREATE TEMP TABLE race_b AS
SELECT * FROM dblink_get_result('cr_race_b') AS t(raised bigint);
CREATE TEMP TABLE race_b_drain AS
SELECT * FROM dblink_get_result('cr_race_b') AS t(raised bigint);

SELECT dblink_exec('cr_race_b', 'COMMIT');

SELECT ok(
    (SELECT raised >= 1 FROM race_a),
    'the first concurrent call sends at least one onset'
);

SELECT is(
    (SELECT raised FROM race_b),
    0::bigint,
    'the losing concurrent call sends nothing'
);

SELECT is(
    (SELECT count(*) FROM public.config_risk_alert
      WHERE setting = 'ignore_checksum_failure'),
    1::bigint,
    'the race leaves one alert row for the setting'
);

SELECT is(
    (SELECT level FROM public.config_risk_alert
      WHERE setting = 'ignore_checksum_failure'),
    1,
    'the surviving alert is the level-1 onset'
);

DELETE FROM public.config_risk_alert;
SELECT dblink_disconnect('cr_race_a');
SELECT dblink_disconnect('cr_race_b');
DROP TABLE race_b_drain;
DROP TABLE race_b;
DROP TABLE race_a;

SELECT * FROM finish();
