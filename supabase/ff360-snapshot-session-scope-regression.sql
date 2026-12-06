-- F3/F6/F12: rollback-only read-scope QA, no staff/session impersonation or mutation.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL ROLE authenticated;
DO $qa$
DECLARE denied int:=0; i int;
BEGIN
 IF auth.uid() IS NOT NULL OR current_user<>'authenticated' THEN RAISE EXCEPTION 'Unbound QA required';END IF;
 FOR i IN 1..2 LOOP
  IF i=2 THEN
   PERFORM set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-00000000f721","role":"authenticated","session_id":"00000000-0000-4000-8000-00000000f722"}',true);
   IF public.ff_step12_session_valid() THEN RAISE EXCEPTION 'Unexpected valid session';END IF;
  END IF;
  BEGIN PERFORM public.ff38_snapshot();RAISE EXCEPTION 'Unauthorized v38 snapshot';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
  BEGIN PERFORM public.ff49_snapshot();RAISE EXCEPTION 'Unauthorized v49 snapshot';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
  BEGIN PERFORM public.ff80_dashboard_metrics(NULL);RAISE EXCEPTION 'Unauthorized dashboard';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
  BEGIN PERFORM public.ff_v12_assembly_snapshot();RAISE EXCEPTION 'Unauthorized assembly snapshot';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
  IF public.ff_v12_assembly_me() IS DISTINCT FROM '{"is_assembly":false}'::jsonb THEN RAISE EXCEPTION 'Assembly identity leaked';END IF;
 END LOOP;
 IF denied<>8 THEN RAISE EXCEPTION 'Expected eight protected snapshot/dashboard denials';END IF;
END $qa$;
RESET ROLE;
SELECT set_config('request.jwt.claims','',true);
DO $qa$
BEGIN
 IF has_function_privilege('authenticated','ff_private.a08_dashboard_scope(uuid)','EXECUTE') OR has_function_privilege('anon','ff_private.a08_dashboard_scope(uuid)','EXECUTE') OR has_function_privilege('service_role','ff_private.a08_dashboard_scope(uuid)','EXECUTE') THEN RAISE EXCEPTION 'Private dashboard scope ACL changed';END IF;
END $qa$;
ROLLBACK;
-- No actual positive session or role/device acceptance inferred.
