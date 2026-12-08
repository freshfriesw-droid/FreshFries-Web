-- Retire the obsolete development-progress source; never substitute an estimate.
-- Target: existing LUXE development database only. Review the live function before applying.
-- No changes to operational records, grants, the existing dashboard contract, or other reports.
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '15s';
DO $guard$
BEGIN
 IF to_regprocedure('ff_private.ff360_progress_dashboard(uuid)') IS NULL THEN
  RAISE EXCEPTION 'Expected development progress function not found';
 END IF;
 IF NOT EXISTS (
  SELECT 1 FROM pg_proc
  WHERE oid = 'ff_private.ff360_progress_dashboard(uuid)'::regprocedure
    AND prorettype = 'jsonb'::regtype
    AND NOT prosecdef AND provolatile = 's'
    AND prosrc LIKE '%ff360_progress_snapshot%'
    AND prosrc LIKE '%source_record%194%'
 ) THEN
  RAISE EXCEPTION 'Unexpected source or function contract; inspect before applying';
 END IF;
END
$guard$;
CREATE TEMP TABLE ff360_progress_acl_before ON COMMIT DROP AS
SELECT proowner, proacl, prosecdef, proconfig, provolatile
FROM pg_proc WHERE oid = 'ff_private.ff360_progress_dashboard(uuid)'::regprocedure;

CREATE OR REPLACE FUNCTION ff_private.ff360_progress_dashboard(p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $function$
BEGIN
 -- NULL explicitly means no current verified development evidence is available.
 -- Do not read, refresh, expose, or invent values from the retired snapshot.
 RETURN NULL;
END
$function$;

DO $verify$
BEGIN
 IF ff_private.ff360_progress_dashboard(NULL) IS NOT NULL
    OR ff_private.ff360_progress_dashboard('00000000-0000-0000-0000-000000000001'::uuid) IS NOT NULL THEN
  RAISE EXCEPTION 'Retired source returned data';
 END IF;
 IF EXISTS (
  SELECT 1
  FROM pg_proc p CROSS JOIN ff360_progress_acl_before b
  WHERE p.oid = 'ff_private.ff360_progress_dashboard(uuid)'::regprocedure
    AND (p.proowner IS DISTINCT FROM b.proowner
     OR p.proacl IS DISTINCT FROM b.proacl
     OR p.prosecdef IS DISTINCT FROM b.prosecdef
     OR p.proconfig IS DISTINCT FROM b.proconfig
     OR p.provolatile IS DISTINCT FROM b.provolatile)
 ) THEN RAISE EXCEPTION 'Function authorization contract changed'; END IF;
END
$verify$;
COMMIT;
