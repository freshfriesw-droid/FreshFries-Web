-- FF47 security regression: synthetic identity and nonexistent session only.
-- No account, token, test result, or business transaction is created.
DO $qa$
DECLARE fake_actor uuid:=gen_random_uuid(); fake_session uuid:=gen_random_uuid(); denied int:=0;
DECLARE r record;
BEGIN
 IF EXISTS(SELECT 1 FROM auth.users WHERE id=fake_actor) OR EXISTS(SELECT 1 FROM public.ff_profiles WHERE user_id=fake_actor) OR EXISTS(SELECT 1 FROM auth.sessions WHERE id=fake_session) THEN RAISE EXCEPTION 'fixture collision'; END IF;
 FOR r IN SELECT p.oid,p.proname FROM pg_proc p WHERE p.pronamespace='public'::regnamespace AND p.proname IN ('ff47_test_case_save','ff47_test_run_create','ff47_test_run_detail','ff47_test_run_set_state','ff47_test_runs_list') LOOP
  IF strpos(pg_get_functiondef(r.oid),'public.ff_step12_session_valid() IS DISTINCT FROM true')=0 OR has_function_privilege('anon',r.oid,'EXECUTE') OR NOT has_function_privilege('authenticated',r.oid,'EXECUTE') THEN RAISE EXCEPTION 'unexpected guard or grant %',r.proname; END IF;
 END LOOP;
 PERFORM set_config('request.jwt.claim.sub',fake_actor::text,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',fake_actor,'role','authenticated','session_id',fake_session,'user_metadata',jsonb_build_object('role','manager'))::text,true);
 EXECUTE 'SET LOCAL ROLE authenticated';
 IF auth.uid() IS DISTINCT FROM fake_actor OR public.ff_step12_session_valid() IS DISTINCT FROM false THEN RAISE EXCEPTION 'synthetic session invalid'; END IF;
 BEGIN PERFORM public.ff47_test_runs_list(); RAISE EXCEPTION 'list accepted'; EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1; END;
 BEGIN PERFORM public.ff47_test_run_detail(fake_session); RAISE EXCEPTION 'detail accepted'; EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1; END;
 BEGIN PERFORM public.ff47_test_run_create('QA-SYNTHETIC','Unauthorized synthetic fixture'); RAISE EXCEPTION 'create accepted'; EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1; END;
 BEGIN PERFORM public.ff47_test_case_save(fake_session,'manager_signoff','passed','synthetic'); RAISE EXCEPTION 'save accepted'; EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1; END;
 BEGIN PERFORM public.ff47_test_run_set_state(fake_session,'completed'); RAISE EXCEPTION 'complete accepted'; EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1; END;
 EXECUTE 'RESET ROLE';
 IF denied<>5 THEN RAISE EXCEPTION 'incomplete test'; END IF;
END $qa$;
SELECT 'PASS' result,5 denied_calls,(SELECT count(*) FROM public.ff47_test_runs) existing_runs,(SELECT count(*) FROM public.ff47_test_run_cases) existing_run_cases,(SELECT count(*) FROM public.ff47_test_catalog WHERE active) active_catalog;
