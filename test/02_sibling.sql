-- 02_sibling.sql: the 0.1.0 sibling boundary.
--
-- pg_limit_runway is the planned sibling in docs/design.md, but 0.1.0 does not read it: the shipped
-- functions have no pg_extension lookup and config_risk() has its basic columns plus pending_restart only. When the
-- expansion is implemented, this file is replaced by the installed, absent and older-sibling suite
-- that docs/design.md requires.
CREATE EXTENSION IF NOT EXISTS pgtap;

BEGIN;

SELECT plan(2);

SELECT ok(
    NOT EXISTS (
        SELECT 1
          FROM pg_proc p
          JOIN pg_depend d ON d.objid = p.oid
                          AND d.classid = 'pg_proc'::regclass
                          AND d.refclassid = 'pg_extension'::regclass
          JOIN pg_extension e ON e.oid = d.refobjid
         WHERE e.extname = 'pg_config_risk'
           AND (p.prosrc ILIKE '%limit_runway%' OR p.prosrc ILIKE '%pg_extension%')
    ),
    'no 0.1.0 function reads pg_limit_runway or pg_extension'
);

SELECT is(
    (SELECT p.proargnames FROM pg_proc p WHERE p.oid = 'public.config_risk()'::regprocedure),
    ARRAY['setting', 'value', 'source', 'pending_restart', 'level', 'risk', 'evidence', 'change_kind', 'fix', 'caveat'],
    'config_risk() keeps its basic columns and adds no sibling field'
);

SELECT * FROM finish();
ROLLBACK;
