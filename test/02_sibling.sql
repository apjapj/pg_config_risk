-- 02_sibling.sql: the optional pg_limit_runway link (0.2.0).
--
-- The autovacuum and track_counts rows carry the wraparound runway: the XID age from pg_database and
-- the date from pg_limit_runway's documented limit_runway_rate(). The file runs the sibling absent,
-- older (0.6.0) and installed (0.7.3), in an awkwardly named schema, failing, and unreadable for a
-- role. The basic columns must be identical in every case. track_counts is the row under test because a superuser can SET it for one
-- transaction; autovacuum would need a reload.
--
-- With the test stand-in (test/fixtures/pg_limit_runway_stub) every assertion runs. With a real
-- pg_limit_runway the stand-in-only rows (sampled series, a forced failure) skip, and the real
-- reader's never-sampled answer is asserted instead. With no pg_limit_runway available at all
-- only the absent case runs.
CREATE EXTENSION IF NOT EXISTS pgtap;

BEGIN;

SELECT plan(30);

DROP EXTENSION IF EXISTS pg_limit_runway;
SET LOCAL track_counts = off;

CREATE TEMP TABLE sib_avail AS
SELECT EXISTS (SELECT 1 FROM pg_available_extension_versions
                WHERE name = 'pg_limit_runway' AND version = '0.7.3') AS has_073,
       EXISTS (SELECT 1 FROM pg_available_extension_versions
                WHERE name = 'pg_limit_runway' AND version = '0.6.0') AS has_060;

-- The 0.1.0 row, built from the same seam: what the basic columns must equal in every case.
CREATE TEMP TABLE sib_basic AS
SELECT r.setting, r.value, r.source, r.level, r.risk, r.evidence, r.change_kind, r.fix, r.caveat
  FROM pg_settings s
  CROSS JOIN LATERAL config_risk_row(s.name, s.setting, s.source) r
 WHERE s.name = 'track_counts';

CREATE TEMP TABLE sib_text0 AS
SELECT format('%s is %s (%s); %s Evidence: %s. Change: %s. Fix: %s. Caveat: %s',
              b.setting, b.value, b.level, b.risk, b.evidence, b.change_kind, b.fix, b.caveat) AS line
  FROM sib_basic b;

CREATE FUNCTION pg_temp.sib_basic_same() RETURNS boolean LANGUAGE sql AS $$
  SELECT count(*) = 1
     AND bool_and(ROW(c.setting, c.value, c.source, c.level, c.risk, c.evidence, c.change_kind, c.fix, c.caveat)
                  IS NOT DISTINCT FROM
                  ROW(b.setting, b.value, b.source, b.level, b.risk, b.evidence, b.change_kind, b.fix, b.caveat))
    FROM config_risk() c JOIN sib_basic b USING (setting)
$$;

CREATE FUNCTION pg_temp.sib_others_bare() RETURNS boolean LANGUAGE sql AS $$
  SELECT coalesce(bool_and(c.runway_state IS NULL AND c.xid_age IS NULL AND c.wraparound_limit IS NULL
                           AND c.wraparound_date IS NULL AND c.runway_detail IS NULL), true)
    FROM config_risk() c
   WHERE c.setting NOT IN ('autovacuum', 'track_counts')
$$;

-- ------------------------------------------------------------------------------------- absent
SELECT is(
    (SELECT array_agg(p.proargnames[i] ORDER BY i)
       FROM pg_proc p, generate_subscripts(p.proargnames, 1) i
      WHERE p.oid = 'public.config_risk()'::regprocedure),
    ARRAY['setting', 'value', 'source', 'pending_restart', 'level', 'risk', 'evidence', 'change_kind',
          'fix', 'caveat', 'runway_state', 'xid_age', 'wraparound_limit', 'wraparound_date',
          'runway_detail'],
    'config_risk() keeps every 0.1.0 column in place and appends the five runway columns'
);
SELECT is((SELECT runway_state FROM config_risk() WHERE setting = 'track_counts'), 'not installed',
          'absent: the track_counts runway is not installed');
SELECT is((SELECT runway_detail FROM config_risk() WHERE setting = 'track_counts'),
          'pg_limit_runway is not installed', 'absent: the detail says why');
SELECT ok(pg_temp.sib_basic_same(), 'absent: the track_counts basic columns equal the 0.1.0 row');
SELECT ok((SELECT runway_state = 'not installed' AND xid_age IS NULL AND wraparound_date IS NULL
             FROM config_risk() WHERE setting = 'track_counts'),
          'absent: config_risk() marks track_counts not installed and carries no value');
SELECT ok(pg_temp.sib_others_bare(), 'absent: every other row carries NULL runway columns');
SELECT is((SELECT t FROM config_risk_text() t WHERE t LIKE 'track_counts is %'),
          (SELECT line FROM sib_text0),
          'absent: the track_counts sentence is the 0.1.0 sentence');

-- ------------------------------------------------------------------------------------- older
DO $$ BEGIN
  IF (SELECT has_060 FROM sib_avail) THEN
    CREATE EXTENSION pg_limit_runway VERSION '0.6.0';
  END IF;
END $$;

SELECT CASE WHEN (SELECT has_060 FROM sib_avail)
            THEN is((SELECT runway_state FROM config_risk() WHERE setting = 'track_counts'), 'not supported',
                    'older: pg_limit_runway 0.6.0 is not supported and its reader is not called')
            ELSE skip('no pg_limit_runway 0.6.0 is available here') END;
SELECT CASE WHEN (SELECT has_060 FROM sib_avail)
            THEN is((SELECT runway_detail FROM config_risk() WHERE setting = 'track_counts'),
                    'pg_limit_runway 0.6.0 is older than 0.7.0', 'older: the detail names the version')
            ELSE skip('no pg_limit_runway 0.6.0 is available here') END;
SELECT CASE WHEN (SELECT has_060 FROM sib_avail)
            THEN ok(pg_temp.sib_basic_same(), 'older: the basic columns are unchanged')
            ELSE skip('no pg_limit_runway 0.6.0 is available here') END;
SELECT CASE WHEN (SELECT has_060 FROM sib_avail)
            THEN is((SELECT t FROM config_risk_text() t WHERE t LIKE 'track_counts is %'),
                    (SELECT line || ' Wraparound runway (not supported): pg_limit_runway 0.6.0 is older than 0.7.0.' FROM sib_text0),
                    'older: the sentence adds the not supported state')
            ELSE skip('no pg_limit_runway 0.6.0 is available here') END;

DROP EXTENSION IF EXISTS pg_limit_runway;

-- ------------------------------------------------------------------------------------- installed
-- In a schema whose name needs quoting, to prove the call is built from extnamespace.
CREATE SCHEMA "runway Sib";
DO $$ BEGIN
  IF (SELECT has_073 FROM sib_avail) THEN
    CREATE EXTENSION pg_limit_runway VERSION '0.7.3' SCHEMA "runway Sib";
  END IF;
END $$;
CREATE TEMP TABLE sib_stub AS
SELECT to_regclass('"runway Sib".limit_runway_stub_rows') IS NOT NULL AS is_stub;

-- The age is read from pg_database; with no series sampled (the stand-in starts empty, and a real
-- pg_limit_runway installed inside this transaction has no history), no database has a date, so the
-- runway is the database with the highest age.
CREATE TEMP TABLE sib_oldest AS
SELECT datname, age(datfrozenxid)::numeric AS xa FROM pg_database
 WHERE datallowconn ORDER BY age(datfrozenxid) DESC, datname LIMIT 1;
CREATE TEMP TABLE sib_here AS
SELECT datname, age(datfrozenxid)::numeric AS xa FROM pg_database WHERE datname = current_database();

SELECT CASE WHEN (SELECT has_073 FROM sib_avail)
            THEN is((SELECT runway_state FROM config_risk() WHERE setting = 'track_counts'), 'measured',
                    'installed: a readable sibling is measured')
            ELSE skip('no pg_limit_runway 0.7.3 is available here') END;
SELECT CASE WHEN (SELECT has_073 FROM sib_avail)
            THEN ok((SELECT c.xid_age = o.xa AND c.wraparound_limit = 2147483648 AND c.wraparound_date IS NULL
                            AND c.runway_detail = format('pg_limit_runway 0.7.3: database %I has XID age %s of 2147483648; no date: not sampled yet; limit_runway_sample() records the age',
                                                         o.datname, o.xa)
                       FROM config_risk() c, sib_oldest o WHERE c.setting = 'track_counts'),
                    'installed, never sampled: the highest age from pg_database, no date, and why')
            ELSE skip('no pg_limit_runway 0.7.3 is available here') END;
SELECT CASE WHEN (SELECT has_073 FROM sib_avail)
            THEN ok(pg_temp.sib_basic_same(), 'installed: the basic columns are unchanged')
            ELSE skip('no pg_limit_runway 0.7.3 is available here') END;
SELECT CASE WHEN (SELECT has_073 FROM sib_avail)
            THEN ok(pg_temp.sib_others_bare(), 'installed: every other row still carries NULL runway columns')
            ELSE skip('no pg_limit_runway 0.7.3 is available here') END;

-- Dated series: this database, template1 with a later date, and a MultiXact series with a sooner one.
-- The soonest xid date wins; a MultiXact series is not the XID wraparound runway.
DO $$ BEGIN
  IF (SELECT is_stub FROM sib_stub) THEN
    INSERT INTO "runway Sib".limit_runway_stub_rows VALUES
      ('xid', format('database %I', current_database()), 3, 'both', '2027-03-01 12:00+00'),
      ('xid', 'database template1', 3, 'both', '2027-09-01 12:00+00'),
      ('multixact', format('database %I', current_database()), 3, 'both', '2027-01-01 12:00+00');
  END IF;
END $$;

SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN is((SELECT xid_age FROM config_risk() WHERE setting = 'track_counts'), (SELECT xa FROM sib_here),
                    'measured: the xid age is pg_database''s, for the database with the soonest date')
            ELSE skip('a real pg_limit_runway installed in this transaction has no samples') END;
SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN is((SELECT wraparound_limit FROM config_risk() WHERE setting = 'track_counts'), 2147483648::numeric,
                    'measured: the wraparound limit')
            ELSE skip('a real pg_limit_runway installed in this transaction has no samples') END;
SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN is((SELECT wraparound_date FROM config_risk() WHERE setting = 'track_counts'), '2027-03-01 12:00+00'::timestamptz,
                    'measured: the wraparound date is the sibling''s projected xid date, not the MultiXact one')
            ELSE skip('a real pg_limit_runway installed in this transaction has no samples') END;
SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN is((SELECT runway_detail FROM config_risk() WHERE setting = 'track_counts'),
                    (SELECT format('pg_limit_runway 0.7.3: database %I has XID age %s of 2147483648; projected wraparound date 2027-03-01', datname, xa) FROM sib_here),
                    'measured: the detail names the database, the age, the limit and the date')
            ELSE skip('a real pg_limit_runway installed in this transaction has no samples') END;
SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN ok(pg_temp.sib_basic_same(), 'measured: the basic columns are unchanged')
            ELSE skip('a real pg_limit_runway installed in this transaction has no samples') END;
SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN is((SELECT t FROM config_risk_text() t WHERE t LIKE 'track_counts is %'),
                    (SELECT l.line || format(' Wraparound runway (measured): pg_limit_runway 0.7.3: database %I has XID age %s of 2147483648; projected wraparound date 2027-03-01.', h.datname, h.xa)
                       FROM sib_text0 l, sib_here h),
                    'measured: the sentence adds the runway')
            ELSE skip('a real pg_limit_runway installed in this transaction has no samples') END;

-- Every database sampled once: an age, no date yet, and why.
DO $$ BEGIN
  IF (SELECT is_stub FROM sib_stub) THEN
    DELETE FROM "runway Sib".limit_runway_stub_rows;
    INSERT INTO "runway Sib".limit_runway_stub_rows
    SELECT 'xid', format('database %I', datname), 1, 'none', NULL FROM pg_database WHERE datallowconn;
  END IF;
END $$;
SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN ok((SELECT c.runway_state = 'measured' AND c.xid_age = o.xa AND c.wraparound_date IS NULL
                            AND c.runway_detail = format('pg_limit_runway 0.7.3: database %I has XID age %s of 2147483648; no date yet: 1 sample so far, and a rate needs two', o.datname, o.xa)
                       FROM config_risk() c, sib_oldest o WHERE c.setting = 'track_counts'),
                    'one sample: the highest age, no date yet, and why')
            ELSE skip('a real pg_limit_runway installed in this transaction has no samples') END;

-- The sampler and the alert senders read the row seam, not config_risk(): they never call the
-- sibling, even with track_counts risky. config_risk() calls it once per allowed database.
CREATE FUNCTION pg_temp.sib_calls() RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE n bigint;
BEGIN
  EXECUTE 'SELECT CASE WHEN is_called THEN last_value ELSE 0 END FROM "runway Sib".limit_runway_stub_calls' INTO n;
  RETURN n;
END $$;
CREATE TEMP TABLE sib_calls0 AS SELECT CASE WHEN (SELECT is_stub FROM sib_stub) THEN pg_temp.sib_calls() END AS n;
SELECT config_risk_sample('2001-01-01 00:00+00');
SELECT config_risk_notify();
SELECT config_risk_notify_resolved();
SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN ok((SELECT pg_temp.sib_calls() = n FROM sib_calls0)
                    AND EXISTS (SELECT 1 FROM config_risk_history
                                 WHERE sampled_at = '2001-01-01 00:00+00' AND setting = 'track_counts'),
                    'the sampler and the senders record track_counts without calling the sibling')
            ELSE skip('only the stand-in counts its calls') END;
SELECT count(*) FROM config_risk();
SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN is((SELECT pg_temp.sib_calls() - n FROM sib_calls0),
                    (SELECT count(*) FROM pg_database WHERE datallowconn),
                    'config_risk() calls limit_runway_rate() once per allowed database, not per row')
            ELSE skip('only the stand-in counts its calls') END;

-- The reader fails: not established, with the error, and the basic row is still there.
SET LOCAL limit_runway_stub.fail = 'on';
SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN ok((SELECT runway_state = 'not established' AND xid_age IS NULL
                            AND runway_detail = 'pg_limit_runway 0.7.3 could not be read: the pg_limit_runway stand-in failed on request'
                       FROM config_risk() WHERE setting = 'track_counts'),
                    'failing: a reader error is not established, with the error')
            ELSE skip('a real pg_limit_runway cannot be made to fail on request') END;
SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN ok(pg_temp.sib_basic_same(), 'failing: the basic columns are unchanged')
            ELSE skip('a real pg_limit_runway cannot be made to fail on request') END;
SET LOCAL limit_runway_stub.fail = 'off';

-- A role that may read config_risk but not the sibling: not established, never an error.
CREATE ROLE config_risk_sib_reader;
GRANT USAGE ON SCHEMA public TO config_risk_sib_reader;
GRANT EXECUTE ON FUNCTION config_risk_row(text, text, text, text, text) TO config_risk_sib_reader;
GRANT EXECUTE ON FUNCTION config_risk() TO config_risk_sib_reader;
SET LOCAL ROLE config_risk_sib_reader;
CREATE TEMP TABLE sib_reader AS SELECT * FROM config_risk() WHERE setting = 'track_counts';
RESET ROLE;
SELECT CASE WHEN (SELECT has_073 FROM sib_avail)
            THEN ok((SELECT runway_state = 'not established' AND runway_detail LIKE 'pg_limit_runway 0.7.3 could not be read: permission denied%'
                       FROM sib_reader),
                    'unreadable: a role without the sibling''s grants gets not established')
            ELSE skip('no pg_limit_runway 0.7.3 is available here') END;
SELECT CASE WHEN (SELECT has_073 FROM sib_avail)
            THEN ok((SELECT count(*) = 1 AND bool_and(r.level = b.level AND r.fix = b.fix)
                       FROM sib_reader r, sib_basic b),
                    'unreadable: that role still gets the basic track_counts row, with the documented 0.1.0 grants only')
            ELSE skip('no pg_limit_runway 0.7.3 is available here') END;

-- Nothing of the sibling's was written: the reader is read-only.
CREATE FUNCTION pg_temp.sib_stub_count() RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE n bigint;
BEGIN
  EXECUTE 'SELECT count(*) FROM "runway Sib".limit_runway_stub_rows' INTO n;
  RETURN n;
END $$;
SELECT CASE WHEN (SELECT is_stub FROM sib_stub)
            THEN is(pg_temp.sib_stub_count(), (SELECT count(*) FROM pg_database WHERE datallowconn),
                    'the sibling''s rows are untouched by every read')
            ELSE skip('only the stand-in has rows to count') END;

SELECT ok(
    NOT EXISTS (
        SELECT 1
          FROM pg_proc p
          JOIN pg_depend d ON d.objid = p.oid
                          AND d.classid = 'pg_proc'::regclass
                          AND d.refclassid = 'pg_extension'::regclass
          JOIN pg_extension e ON e.oid = d.refobjid
         WHERE e.extname = 'pg_config_risk'
           AND p.prosrc ILIKE '%limit_runway%'
           AND p.oid <> 'public.config_risk()'::regprocedure
    ),
    'only config_risk() names pg_limit_runway'
);

SELECT * FROM finish();
ROLLBACK;
