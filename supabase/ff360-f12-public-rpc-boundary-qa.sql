-- F12: explicit public RPC boundary acceptance for FF360-linked functions.
-- Read-only administrator test; no users, grants, or transactions are created.
-- The source-text discovery is a review aid, not a complete dependency graph.
-- Any changed/missing/new directly linked RPC requires explicit review.
DO $qa$
DECLARE
  e record; fn oid; discovered integer; matched integer := 0;
BEGIN
  FOR e IN SELECT * FROM (VALUES
    ('public.ff360_branch_manager_overview()',true),
    ('public.ff38_create_delivery_order(uuid,text,text,jsonb,numeric,text)',false),
    ('public.ff38_create_order_addition(uuid,jsonb)',false),
    ('public.ff49_catalog()',true),
    -- PR222: legacy direct reservation mutation explicitly denied; keep service grant.
    ('public.ff49_create_reservation(uuid,text,text,timestamptz,jsonb,text)',false),
    -- PR199: existing cashier snapshot now includes FF360 read-only readiness.
    ('public.ff49_snapshot()',true),
    ('public.ff50_change_request(uuid,jsonb,text)',true),
    ('public.ff52_late_addition_create(uuid,jsonb)',true),
    ('public.ff52_regular_addition_create(uuid,jsonb)',true),
    ('public.ff62_create_pinned_order(uuid,text,text,jsonb,numeric,text)',true),
    ('public.ff80_dashboard_metrics(uuid)',true),
    ('public.ff_burger_menu()',true),
    ('public.ff_burger_send(uuid,text,uuid,text,jsonb,text,uuid)',true)
  ) AS expected(signature, auth_allowed)
  LOOP
    fn := to_regprocedure(e.signature);
    IF fn IS NULL THEN RAISE EXCEPTION 'F12 expected RPC missing: %',e.signature; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid=fn
      AND (p.prosrc ILIKE '%ff360%' OR p.proname LIKE 'ff360%')
      AND p.prosecdef AND 'search_path=""'=ANY(p.proconfig))
    THEN RAISE EXCEPTION 'F12 RPC definition boundary changed: %',e.signature; END IF;
    IF has_function_privilege('anon',fn,'EXECUTE')
      OR has_function_privilege('authenticated',fn,'EXECUTE') IS DISTINCT FROM e.auth_allowed
    THEN RAISE EXCEPTION 'F12 RPC ACL changed: %',e.signature; END IF;
    matched := matched + 1;
  END LOOP;
  IF NOT has_function_privilege('service_role','public.ff49_create_reservation(uuid,text,text,timestamptz,jsonb,text)','EXECUTE')
    OR md5(pg_get_functiondef('public.ff49_create_reservation(uuid,text,text,timestamptz,jsonb,text)'::regprocedure)) IS DISTINCT FROM '891d8356b06aaa8b62f864ff0c6f579f'
    OR md5(pg_get_functiondef('public.ff49_snapshot()'::regprocedure)) IS DISTINCT FROM 'c5fb7a8e5326c938ca1e98cd5ba9ab9b'
    THEN RAISE EXCEPTION 'F12 reviewed reservation/snapshot boundary changed'; END IF;
  SELECT count(*) INTO discovered FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public' AND (p.prosrc ILIKE '%ff360%' OR p.proname LIKE 'ff360%');
  IF discovered <> matched THEN RAISE EXCEPTION 'F12 unreviewed directly linked RPC'; END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname IN ('anon','authenticated','service_role')
    AND has_schema_privilege(rolname,'public','CREATE'))
    THEN RAISE EXCEPTION 'F12 client CREATE in public schema'; END IF;
  IF (SELECT count(*) FROM public.ff_branches WHERE active) <> 3
    OR (SELECT count(DISTINCT code) FROM public.ff_branches
        WHERE active AND code IN ('cairo','sam_mall','khamseen')) <> 3
    THEN RAISE EXCEPTION 'F12 active branch scope changed'; END IF;
END $qa$;
SELECT 'PASS: F12 directly linked RPC metadata and branch scope' AS result,
  13 AS reviewed_signatures, 0 AS anon_execute, 10 AS authenticated_execute,
  3 AS authenticated_denied, 3 AS active_branches;
