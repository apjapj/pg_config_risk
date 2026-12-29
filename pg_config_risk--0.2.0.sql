-- pg_config_risk 0.2.0: Diagnose, Act, Review and Detect, with the optional pg_limit_runway link.
--
-- The readers, command, sampler, history, alert state and senders are present.
-- No table is written by a reader, and no statement is run by this script.
-- scripts/check-contract.sh and test/00_install.sql enforce that.

-- Stage 2: Diagnose. The rules are fixed. The row helper is an internal classification seam so the
-- fixed list can be tested for values that a running cluster cannot be given without a restart.
CREATE FUNCTION @extschema@.config_risk_row(
  p_setting             text,
  p_value               text,
  p_source              text,
  p_archive_command     text DEFAULT NULL,
  p_archive_library     text DEFAULT NULL
)
RETURNS TABLE (
  setting      text,
  value        text,
  source       text,
  level        text,
  risk         text,
  evidence     text,
  change_kind  text,
  fix          text,
  caveat       text
)
LANGUAGE sql
IMMUTABLE
SET search_path = pg_catalog, pg_temp
AS $fn$
  SELECT r.setting, r.value, coalesce(p_source, 'unknown'), r.level, r.risk, r.evidence,
         r.change_kind, r.fix, r.caveat
    FROM (VALUES
      ('fsync', 'off', 'corruption',
       'A crash can leave the cluster unrecoverable; good hardware is not enough.',
       'WAL 19.5.1',
       'reload, then force dirty buffers to disk',
       'ALTER SYSTEM SET fsync = ''on'';',
       'Atomic storage or a throwaway cluster may make this deliberate; SQL cannot see the hardware.'),
      ('full_page_writes', 'off', 'corruption',
       'A system failure can cause unrecoverable or silent corruption.',
       'WAL 19.5.1',
       'reload',
       'ALTER SYSTEM SET full_page_writes = ''on'';',
       'Atomic 8 kB page writes could remove the torn-page risk; SQL cannot see them.'),
      ('zero_damaged_pages', 'on', 'corruption',
       'A damaged page is zeroed in memory, destroying all rows on it.',
       'Developer 19.17',
       'reload, then recreate the relation',
       'ALTER SYSTEM SET zero_damaged_pages = ''off'';',
       'Turning it off does not restore pages already zeroed; recreate the relation.'),
      ('ignore_checksum_failure', 'on', 'corruption',
       'A checksum failure is ignored, hiding or propagating corruption.',
       'Developer 19.17',
       'reload',
       'ALTER SYSTEM SET ignore_checksum_failure = ''off'';',
       'Turning it off does not repair corruption already ignored; check checksums and backups.'),
      ('ignore_invalid_pages', 'on', 'corruption',
       'Invalid WAL page references are ignored in recovery, hiding data loss.',
       'Developer 19.17',
       'restart',
       'ALTER SYSTEM SET ignore_invalid_pages = ''off'';',
       'Turning it off does not recover invalid pages already ignored.'),
      ('synchronous_commit', 'off', 'durability',
       'Recent commits can be lost on a crash; the database stays consistent.',
       'WAL 19.5.1, 28.4',
       'reload; new sessions only',
       'ALTER SYSTEM SET synchronous_commit = ''on'';',
       'A read-only clone or batch loader may choose this; session and role overrides are not visible.'),
      ('data_checksums', 'off', 'protection',
       'I/O corruption is not detected.',
       'initdb, pg_checksums',
       'offline: clean shutdown, then pg_checksums --enable',
       'pg_checksums --enable',
       'Turning checksums on does not prove existing pages are valid; run pg_checksums --check offline.'),
      ('autovacuum', 'off', 'protection',
       'Ordinary cleanup and analyze stop; only the wraparound emergency path remains.',
       'Vacuum 19.10.1',
       'reload',
       'ALTER SYSTEM SET autovacuum = ''on'';',
       'The wraparound emergency path remains; per-table autovacuum settings are not read.'),
      ('track_counts', 'off', 'protection',
       'Autovacuum cannot work and activity statistics are not collected.',
       'Statistics 19.9.1',
       'reload',
       'ALTER SYSTEM SET track_counts = ''on'';',
       'Per-table statistics and the reasons a table is not vacuumed are not read.'),
      ('archive_mode', 'on', 'protection',
       'Archiving does nothing: no recoverable archive, and WAL accumulates.',
       'Continuous Archiving 25.3.1',
       'reload after setting archive_command or archive_library',
       'SET archive_command or archive_library, then reload.',
       'A non-empty archive_command may still fail; pg_stat_archiver and the server log are not read.')
    ) AS r(setting, value, level, risk, evidence, change_kind, fix, caveat)
   WHERE r.setting = p_setting
     AND r.value = p_value
     AND (r.setting <> 'archive_mode'
          OR (coalesce(pg_catalog.btrim(p_archive_command), '') = ''
              AND coalesce(pg_catalog.btrim(p_archive_library), '') = ''))
   LIMIT 1;
$fn$;

COMMENT ON FUNCTION @extschema@.config_risk_row(text, text, text, text, text) IS
  'Internal fixed-rule classification seam for config_risk(). It reads no catalog and writes nothing.';
-- 0.2.0: the optional pg_limit_runway link. The autovacuum and track_counts rows carry the
-- wraparound runway: the XID age of the database that reaches wraparound first, the wraparound limit
-- and the projected date. The age is read from pg_database; the date comes from pg_limit_runway's
-- documented limit_runway_rate('xid', 'database <name>'), one cheap history lookup per database
-- (limit_runway_findings() would run every probe the sibling has: seconds on a large catalog). The
-- sibling is found in pg_extension, its function is called read-only with the caller's rights, only
-- when one of those two rows is risky and only once per call; nothing is written. Every other row,
-- and these two rows without the sibling, carry NULL. The lookup lives in config_risk() itself, so a
-- role granted config_risk() in 0.1.0 needs no new grant. The sampler and the alert senders read the
-- row seam directly and never pay for the runway.
CREATE FUNCTION @extschema@.config_risk()
RETURNS TABLE (
  setting      text,
  value        text,
  source       text,
  pending_restart boolean,
  level        text,
  risk         text,
  evidence     text,
  change_kind  text,
  fix          text,
  caveat       text,
  runway_state     text,
  xid_age          numeric,
  wraparound_limit numeric,
  wraparound_date  timestamptz,
  runway_detail    text
)
LANGUAGE plpgsql
STABLE
SET search_path = pg_catalog, pg_temp
AS $fn$
#variable_conflict use_column
DECLARE
  k         record;
  d         record;
  f         record;
  v_db      text;
  v_source  text;
  v_samples bigint;
  v_read    boolean := false;
  v_version text;
  v_schema  text;
  v_parsed  int[];
  v_state   text;
  v_age     numeric;
  v_limit   numeric;
  v_date    timestamptz;
  v_detail  text;
BEGIN
  FOR k IN
    SELECT b.setting AS b_setting, b.value AS b_value, b.source AS b_source,
           st.pending_restart AS b_pending, b.level AS b_level, b.risk AS b_risk,
           b.evidence AS b_evidence, b.change_kind AS b_change, b.fix AS b_fix, b.caveat AS b_caveat
      FROM pg_catalog.pg_settings st
      CROSS JOIN LATERAL @extschema@.config_risk_row(
        st.name,
        st.setting,
        st.source,
        (SELECT a.setting FROM pg_catalog.pg_settings a WHERE a.name = 'archive_command'),
        (SELECT a.setting FROM pg_catalog.pg_settings a WHERE a.name = 'archive_library')
      ) b
     ORDER BY CASE b.level
                WHEN 'corruption' THEN 1
                WHEN 'durability' THEN 2
                WHEN 'protection' THEN 3
                ELSE 4
              END,
              b.setting
  LOOP
    IF k.b_setting IN ('autovacuum', 'track_counts') AND NOT v_read THEN
      v_read := true;
      SELECT e.extversion, n.nspname
        INTO v_version, v_schema
        FROM pg_catalog.pg_extension e
        JOIN pg_catalog.pg_namespace n ON n.oid = e.extnamespace
       WHERE e.extname = 'pg_limit_runway';

      IF v_version IS NULL THEN
        v_state := 'not installed';
        v_detail := 'pg_limit_runway is not installed';
      ELSE
        BEGIN
          v_parsed := pg_catalog.string_to_array(
                        pg_catalog.regexp_replace(v_version, '[^0-9.].*$', ''), '.')::int[];
        EXCEPTION WHEN others THEN
          v_parsed := NULL;
        END;
        IF v_parsed IS NULL OR pg_catalog.cardinality(v_parsed) = 0 OR v_parsed OPERATOR(pg_catalog.<) ARRAY[0, 7, 0] THEN
          v_state := 'not supported';
          v_detail := pg_catalog.format('pg_limit_runway %s is older than 0.7.0', v_version);
        ELSE
          BEGIN
            v_db := NULL;
            FOR d IN
              SELECT dd.datname AS d_name, pg_catalog.age(dd.datfrozenxid)::numeric AS d_age
                FROM pg_catalog.pg_database dd
               WHERE dd.datallowconn
               ORDER BY dd.datname
            LOOP
              EXECUTE pg_catalog.format('SELECT x.until_date, x.rate_source, x.samples FROM %I.limit_runway_rate($1, $2) x',
                             v_schema)
                 INTO f USING 'xid'::text, pg_catalog.format('database %I', d.d_name);
              -- The database that reaches wraparound first: the soonest projected date, then the
              -- highest age.
              IF v_db IS NULL
                 OR (f.until_date IS NOT NULL AND (v_date IS NULL OR f.until_date < v_date))
                 OR (f.until_date IS NOT DISTINCT FROM v_date AND d.d_age > v_age) THEN
                v_db := d.d_name;
                v_age := d.d_age;
                v_date := f.until_date;
                v_source := f.rate_source;
                v_samples := f.samples;
              END IF;
            END LOOP;
            v_state := 'measured';
            v_limit := 2147483648;
            v_detail := pg_catalog.format('pg_limit_runway %s: database %I has XID age %s of %s; %s',
                               v_version, v_db, v_age, v_limit,
                               CASE WHEN v_date IS NOT NULL
                                    THEN pg_catalog.format('projected wraparound date %s',
                                                pg_catalog.to_char(v_date AT TIME ZONE 'UTC', 'YYYY-MM-DD'))
                                    WHEN v_samples IS NULL
                                    THEN 'no date: not sampled yet; limit_runway_sample() records the age'
                                    WHEN v_source = 'none'
                                    THEN pg_catalog.format('no date yet: %s sample so far, and a rate needs two', v_samples)
                                    WHEN v_source = 'flat'
                                    THEN pg_catalog.format('no date: not moving over %s samples', v_samples)
                                    ELSE pg_catalog.format('no projected date (%s)', v_source)
                               END);
          EXCEPTION WHEN others THEN
            v_state := 'not established';
            v_age := NULL; v_limit := NULL; v_date := NULL;
            v_detail := pg_catalog.format('pg_limit_runway %s could not be read: %s', v_version, SQLERRM);
          END;
        END IF;
      END IF;
    END IF;

    setting := k.b_setting;
    value := k.b_value;
    source := k.b_source;
    pending_restart := k.b_pending;
    level := k.b_level;
    risk := k.b_risk;
    evidence := k.b_evidence;
    change_kind := k.b_change;
    fix := k.b_fix;
    caveat := k.b_caveat;
    IF k.b_setting IN ('autovacuum', 'track_counts') THEN
      runway_state := v_state;
      xid_age := v_age;
      wraparound_limit := v_limit;
      wraparound_date := v_date;
      runway_detail := v_detail;
    ELSE
      runway_state := NULL;
      xid_age := NULL;
      wraparound_limit := NULL;
      wraparound_date := NULL;
      runway_detail := NULL;
    END IF;
    RETURN NEXT;
  END LOOP;
END;
$fn$;

COMMENT ON FUNCTION @extschema@.config_risk() IS
  'Which setting is putting my data at risk? One row per fixed-list risky setting, worst first. Since 0.2.0 the autovacuum and track_counts rows carry the wraparound runway (not installed, not supported, not established or measured): the XID age from pg_database and the date from pg_limit_runway''s limit_runway_rate(), with the caller''s rights. Read-only.';

CREATE FUNCTION @extschema@.config_risk_text()
RETURNS SETOF text
LANGUAGE sql
STABLE
SET search_path = pg_catalog, pg_temp
AS $fn$
  SELECT pg_catalog.format('%s is %s (%s); %s Evidence: %s. Change: %s. Fix: %s. Caveat: %s',
                r.setting, r.value, r.level, r.risk, r.evidence,
                r.change_kind, r.fix, r.caveat)
         || CASE WHEN r.runway_state IS NULL OR r.runway_state = 'not installed' THEN ''
                 ELSE pg_catalog.format(' Wraparound runway (%s): %s.', r.runway_state, r.runway_detail)
            END
    FROM @extschema@.config_risk() r
   ORDER BY CASE r.level
              WHEN 'corruption' THEN 1
              WHEN 'durability' THEN 2
              WHEN 'protection' THEN 3
              ELSE 4
            END,
            r.setting;
$fn$;

COMMENT ON FUNCTION @extschema@.config_risk_text() IS
  'One sentence per risky setting, zero rows when nothing is risky. Since 0.2.0 the autovacuum and track_counts sentences add the pg_limit_runway wraparound runway when that sibling is installed. Read-only.';

REVOKE EXECUTE ON FUNCTION @extschema@.config_risk() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.config_risk_text() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.config_risk_row(text, text, text, text, text) FROM PUBLIC;

-- Stage 3: Act. It prints one command or offline procedure per finding. It never runs ALTER SYSTEM,
-- never reloads, never restarts and never changes a setting.
CREATE FUNCTION @extschema@.config_risk_command_row(
  p_setting text,
  p_value   text,
  p_source  text
)
RETURNS TABLE (
  setting     text,
  value       text,
  source      text,
  command     text,
  runnable    boolean,
  cost        text,
  risk        text,
  reason      text,
  certainty   text
)
LANGUAGE sql
IMMUTABLE
SET search_path = pg_catalog, pg_temp
AS $fn$
  SELECT r.setting, p_value, coalesce(p_source, 'unknown'),
         r.command, r.runnable, r.cost, r.risk, r.reason, 'derived'::text
    FROM (VALUES
      ('fsync',
       'ALTER SYSTEM SET fsync = ''on'';',
       true,
       'reload; then force dirty buffers to disk',
       'The setting does not prove the storage is safe; a crash during the change can still lose data.',
       NULL::text),
      ('full_page_writes',
       'ALTER SYSTEM SET full_page_writes = ''on'';',
       true,
       'reload',
       'This protects future writes; it does not repair pages already torn by a system failure.',
       NULL::text),
      ('zero_damaged_pages',
       'ALTER SYSTEM SET zero_damaged_pages = ''off'';',
       true,
       'reload; then recreate the affected relation',
       'Turning it off does not restore pages already zeroed on disk; recreate the relation from a good copy.',
       NULL::text),
      ('ignore_checksum_failure',
       'ALTER SYSTEM SET ignore_checksum_failure = ''off'';',
       true,
       'reload',
       'Turning it off does not repair corruption already ignored; check checksums and backups.',
       NULL::text),
      ('ignore_invalid_pages',
       'ALTER SYSTEM SET ignore_invalid_pages = ''off'';',
       true,
       'restart',
       'Turning it off does not recover invalid pages already ignored; validate recovery before relying on it.',
       NULL::text),
      ('synchronous_commit',
       'ALTER SYSTEM SET synchronous_commit = ''on'';',
       true,
       'reload; new sessions only',
       'This changes the default for new sessions; existing sessions and role overrides are not changed.',
       NULL::text),
      ('data_checksums',
       'pg_checksums --enable',
       true,
       'offline: clean shutdown and full offline cluster scan',
       'This scans and writes every data file; it cannot repair corruption already present.',
       NULL::text),
      ('autovacuum',
       'ALTER SYSTEM SET autovacuum = ''on'';',
       true,
       'reload; new autovacuum workers only; autovacuum catch-up',
       'The catch-up work can take time; per-table settings are not changed.',
       NULL::text),
      ('track_counts',
       'ALTER SYSTEM SET track_counts = ''on'';',
       true,
       'reload; statistics collection resumes; autovacuum catch-up may be needed',
       'The counters lost while it was off are not recovered; autovacuum catch-up may be needed.',
       NULL::text),
      ('archive_mode',
       'ALTER SYSTEM SET archive_command = ''<archive command>'';',
       false,
       'reload after setting archive_command or archive_library; archiving catch-up',
       'A placeholder is not a working archive command; make the archive target real before reloading.',
       'the operator must choose an archive_command or archive_library; this placeholder is not runnable')
    ) AS r(setting, command, runnable, cost, risk, reason)
   WHERE r.setting = p_setting
   LIMIT 1;
$fn$;

COMMENT ON FUNCTION @extschema@.config_risk_command_row(text, text, text) IS
  'Internal: map one fixed-list setting to its printed command or offline procedure. It runs nothing.';

CREATE FUNCTION @extschema@.config_risk_command()
RETURNS TABLE (
  setting     text,
  value       text,
  source      text,
  command     text,
  runnable    boolean,
  cost        text,
  risk        text,
  reason      text,
  certainty   text
)
LANGUAGE sql
STABLE
SET search_path = pg_catalog, pg_temp
AS $fn$
  SELECT r.setting, r.value, r.source,
         c.command, c.runnable, c.cost, c.risk, c.reason, c.certainty
    FROM @extschema@.config_risk() r
    CROSS JOIN LATERAL @extschema@.config_risk_command_row(r.setting, r.value, r.source) c
   ORDER BY CASE r.level
              WHEN 'corruption' THEN 1
              WHEN 'durability' THEN 2
              WHEN 'protection' THEN 3
              ELSE 4
            END,
            r.setting;
$fn$;

COMMENT ON FUNCTION @extschema@.config_risk_command() IS
  'One printed command or offline procedure per risky setting, with its cost and risk. It never runs anything.';

REVOKE EXECUTE ON FUNCTION @extschema@.config_risk_command() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.config_risk_command_row(text, text, text) FROM PUBLIC;

-- Stage 4: Review. One snapshot header per sample; a clean sample has no history rows and carries
-- clean = true. history is the risky set at that sample, with its source and risk level. The sampler
-- is the only writer.
CREATE TABLE @extschema@.config_risk_snapshot (
  sampled_at timestamptz PRIMARY KEY,
  findings   int NOT NULL,
  clean      boolean NOT NULL
);

COMMENT ON TABLE @extschema@.config_risk_snapshot IS
  'One row per config_risk_sample() call. clean = true is the clean marker: the sample found no risky setting.';

CREATE TABLE @extschema@.config_risk_history (
  sampled_at timestamptz NOT NULL REFERENCES @extschema@.config_risk_snapshot(sampled_at) ON DELETE CASCADE,
  setting    text NOT NULL,
  value      text NOT NULL,
  source     text,
  level      text NOT NULL,
  PRIMARY KEY (sampled_at, setting)
);

COMMENT ON TABLE @extschema@.config_risk_history IS
  'The risky settings and their sources at each sample. The header snapshot carries the clean marker. It stores no query text and no credentials.';

REVOKE ALL ON TABLE @extschema@.config_risk_snapshot FROM PUBLIC;
REVOKE ALL ON TABLE @extschema@.config_risk_history FROM PUBLIC;

SELECT pg_catalog.pg_extension_config_dump('@extschema@.config_risk_snapshot', '');
SELECT pg_catalog.pg_extension_config_dump('@extschema@.config_risk_history', '');

CREATE FUNCTION @extschema@.config_risk_sample(
  p_sampled_at timestamptz DEFAULT NULL
)
RETURNS TABLE (
  sampled_at timestamptz,
  findings   int,
  clean      boolean
)
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
  v_at    timestamptz;
  v_count int;
BEGIN
  v_at := coalesce(p_sampled_at, pg_catalog.now());

  IF EXISTS (SELECT 1 FROM @extschema@.config_risk_snapshot s WHERE s.sampled_at = v_at) THEN
    RAISE EXCEPTION 'config_risk_sample: a sample already exists at %', v_at
      USING ERRCODE = 'unique_violation';
  END IF;

  INSERT INTO @extschema@.config_risk_snapshot (sampled_at, findings, clean)
  VALUES (v_at, 0, true);

  -- 0.2.0: the row seam directly, not config_risk(), so a sample never pays for the runway lookup.
  INSERT INTO @extschema@.config_risk_history (sampled_at, setting, value, source, level)
  SELECT v_at, b.setting, b.value, b.source, b.level
    FROM pg_catalog.pg_settings st
    CROSS JOIN LATERAL @extschema@.config_risk_row(
      st.name,
      st.setting,
      st.source,
      (SELECT a.setting FROM pg_catalog.pg_settings a WHERE a.name = 'archive_command'),
      (SELECT a.setting FROM pg_catalog.pg_settings a WHERE a.name = 'archive_library')
    ) b;
  GET DIAGNOSTICS v_count = ROW_COUNT;

  UPDATE @extschema@.config_risk_snapshot s
     SET findings = v_count, clean = (v_count = 0)
   WHERE s.sampled_at = v_at;

  RETURN QUERY SELECT v_at, v_count, (v_count = 0);
END;
$fn$;

COMMENT ON FUNCTION @extschema@.config_risk_sample(timestamptz) IS
  'Record one sample: a clean marker or the risky set with each source and level. The only writer of the history.';

CREATE FUNCTION @extschema@.config_risk_prune(
  p_older_than interval DEFAULT '30 days'
)
RETURNS TABLE (
  snapshots    bigint,
  history_rows bigint
)
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
  v_cutoff  timestamptz;
  v_history bigint;
  v_samples bigint;
BEGIN
  IF p_older_than IS NULL OR p_older_than < interval '0' THEN
    RAISE EXCEPTION 'config_risk_prune: the interval must not be negative or null'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  v_cutoff := pg_catalog.now() - p_older_than;
  DELETE FROM @extschema@.config_risk_history h WHERE h.sampled_at < v_cutoff;
  GET DIAGNOSTICS v_history = ROW_COUNT;
  DELETE FROM @extschema@.config_risk_snapshot s WHERE s.sampled_at < v_cutoff;
  GET DIAGNOSTICS v_samples = ROW_COUNT;
  RETURN QUERY SELECT v_samples, v_history;
END;
$fn$;

COMMENT ON FUNCTION @extschema@.config_risk_prune(interval) IS
  'Delete samples and their history older than the interval and return the rows removed. The default retention is 30 days; nothing schedules it.';

-- Stage 4: Detect. One standing alert per setting. v0 is binary and never escalates: level is 1
-- and previous_level is null at onset. The payload carries the setting and its source, never text
-- from a configuration file.
CREATE TABLE @extschema@.config_risk_alert (
  setting     text PRIMARY KEY,
  level       int NOT NULL,
  first_seen  timestamptz NOT NULL,
  last_notified timestamptz NOT NULL,
  value       text NOT NULL,
  source      text,
  risk_level  text NOT NULL
);

COMMENT ON TABLE @extschema@.config_risk_alert IS
  'Settings currently alerting. It stores the standing incident state, not a history, and it carries no query text.';

REVOKE ALL ON TABLE @extschema@.config_risk_alert FROM PUBLIC;

CREATE FUNCTION @extschema@.config_risk_notify()
RETURNS bigint
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
  r          record;
  v_inserted int;
  v_count    bigint := 0;
  v_subject  text;
BEGIN
  -- 0.2.0: the row seam directly, not config_risk(), so an alert run never pays for the runway lookup.
  FOR r IN
    SELECT b.setting, b.value, b.source, b.level
      FROM pg_catalog.pg_settings st
      CROSS JOIN LATERAL @extschema@.config_risk_row(
        st.name,
        st.setting,
        st.source,
        (SELECT a.setting FROM pg_catalog.pg_settings a WHERE a.name = 'archive_command'),
        (SELECT a.setting FROM pg_catalog.pg_settings a WHERE a.name = 'archive_library')
      ) b
     ORDER BY b.setting
  LOOP
    INSERT INTO @extschema@.config_risk_alert
      (setting, level, first_seen, last_notified, value, source, risk_level)
    VALUES (r.setting, 1, pg_catalog.now(), pg_catalog.now(), r.value, r.source, r.level)
    ON CONFLICT (setting) DO NOTHING;
    GET DIAGNOSTICS v_inserted = ROW_COUNT;
    IF v_inserted = 0 THEN
      CONTINUE;
    END IF;

    v_subject := pg_catalog.format('setting %s', r.setting);
    PERFORM pg_catalog.pg_notify('config_risk', pg_catalog.json_build_object(
      'tool',             'pg_config_risk',
      'channel',          'config_risk',
      'event',            'alerting',
      'subject',          v_subject,
      'sampled_at',       pg_catalog.now(),
      'level',            1,
      'previous_level',   NULL,
      'setting',          r.setting,
      'value',            r.value,
      'source',           r.source,
      'risk_level',       r.level
    )::text);
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END;
$fn$;

COMMENT ON FUNCTION @extschema@.config_risk_notify() IS
  'Send alerting once per newly risky setting on the config_risk channel. No escalation in v0; no query text.';

CREATE FUNCTION @extschema@.config_risk_notify_resolved()
RETURNS bigint
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
  a         record;
  v_count   bigint := 0;
  v_subject text;
BEGIN
  FOR a IN SELECT * FROM @extschema@.config_risk_alert ORDER BY setting LOOP
    -- 0.2.0: the row seam directly, not config_risk(), so this never pays for the runway lookup.
    IF EXISTS (SELECT 1
                 FROM pg_catalog.pg_settings st
                 CROSS JOIN LATERAL @extschema@.config_risk_row(
                   st.name,
                   st.setting,
                   st.source,
                   (SELECT ac.setting FROM pg_catalog.pg_settings ac WHERE ac.name = 'archive_command'),
                   (SELECT ac.setting FROM pg_catalog.pg_settings ac WHERE ac.name = 'archive_library')
                 ) b
                WHERE b.setting = a.setting) THEN
      CONTINUE;
    END IF;

    DELETE FROM @extschema@.config_risk_alert x WHERE x.setting = a.setting;
    v_subject := pg_catalog.format('setting %s', a.setting);
    PERFORM pg_catalog.pg_notify('config_risk', pg_catalog.json_build_object(
      'tool',             'pg_config_risk',
      'channel',          'config_risk',
      'event',            'cleared',
      'subject',          v_subject,
      'sampled_at',       pg_catalog.now(),
      'level',            a.level,
      'setting',          a.setting,
      'value',            a.value,
      'source',           a.source,
      'risk_level',       a.risk_level
    )::text);
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END;
$fn$;

COMMENT ON FUNCTION @extschema@.config_risk_notify_resolved() IS
  'Send cleared once for each stored alert whose setting is no longer risky, then forget it.';

REVOKE EXECUTE ON FUNCTION @extschema@.config_risk_sample(timestamptz) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.config_risk_prune(interval) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.config_risk_notify() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.config_risk_notify_resolved() FROM PUBLIC;
