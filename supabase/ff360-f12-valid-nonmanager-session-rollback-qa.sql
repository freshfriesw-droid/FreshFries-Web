-- F12: SQL-only session guard and manager isolation regression.
-- Synthetic non-manager identity/session in an intentionally rolled-back subtransaction.
-- No password, login token, real owner identity, external authentication, or persistent grant.
-- Never relax the owner-only manager constraint to run this test.
DO $qa$
DECLARE
 actor uuid:=gen_random_uuid(); sid uuid:=gen_random_uuid(); bogus uuid:=gen_random_uuid();
 before_users bigint; before_sessions bigint; before_profiles bigint; before_runs bigint; before_cases bigint; before_audit bigint;
 passed int:=0; denied_constraint text; claims jsonb;
BEGIN
 SELECT count(*) INTO before_users FROM auth.users;
 SELECT count(*) INTO before_sessions FROM auth.sessions;
 SELECT count(*) INTO before_profiles FROM public.ff_profiles;
 SELECT count(*) INTO before_runs FROM public.ff47_test_runs;
 SELECT count(*) INTO before_cases FROM public.ff47_test_run_cases;
 SELECT count(*) INTO before_audit FROM public.ff47_test_audit;
 IF EXISTS(SELECT 1 FROM auth.users WHERE id=actor) OR EXISTS(SELECT 1 FROM auth.sessions WHERE id=sid) THEN RAISE EXCEPTION 'fixture collision'; END IF;
 BEGIN
  INSERT INTO auth.users(id) VALUES(actor);
  BEGIN
   INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(actor,'SYNTHETIC QA ONLY','manager',true);
   RAISE EXCEPTION 'FAIL: second manager allowed';
  EXCEPTION WHEN check_violation THEN
   GET STACKED DIAGNOSTICS denied_constraint=CONSTRAINT_NAME;
   IF denied_constraint IS DISTINCT FROM 'ff360_owner_manager_identity' THEN RAISE EXCEPTION 'unexpected constraint: %',denied_constraint; END IF;
   passed:=passed+1;
  END;
  INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(actor,'SYNTHETIC QA ONLY','supervisor',true);
  INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,actor,statement_timestamp(),statement_timestamp(),statement_timestamp()+interval '1 hour');
  claims:=jsonb_build_object('sub',actor,'role','authenticated','session_id',sid,'user_metadata',jsonb_build_object('role','manager'));
  PERFORM set_config('request.jwt.claim.sub',actor::text,true);
  PERFORM set_config('request.jwt.claims',claims::text,true);
  EXECUTE 'SET LOCAL ROLE authenticated';
  IF auth.uid() IS DISTINCT FROM actor OR public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL: valid synthetic session rejected'; END IF;
  passed:=passed+1;
  IF public.ff_is_manager() IS DISTINCT FROM false THEN RAISE EXCEPTION 'FAIL: spoofed role accepted'; END IF;
  passed:=passed+1;
  BEGIN PERFORM public.ff47_test_runs_list(); RAISE EXCEPTION 'FAIL: list'; EXCEPTION WHEN insufficient_privilege THEN passed:=passed+1; END;
  BEGIN PERFORM public.ff47_test_run_detail(bogus); RAISE EXCEPTION 'FAIL: detail'; EXCEPTION WHEN insufficient_privilege THEN passed:=passed+1; END;
  BEGIN PERFORM public.ff47_test_run_create('QA-SYNTHETIC','Synthetic forbidden test'); RAISE EXCEPTION 'FAIL: create'; EXCEPTION WHEN insufficient_privilege THEN passed:=passed+1; END;
  BEGIN PERFORM public.ff47_test_case_save(bogus,'manager_signoff','passed','synthetic'); RAISE EXCEPTION 'FAIL: save'; EXCEPTION WHEN insufficient_privilege THEN passed:=passed+1; END;
  BEGIN PERFORM public.ff47_test_run_set_state(bogus,'completed'); RAISE EXCEPTION 'FAIL: complete'; EXCEPTION WHEN insufficient_privilege THEN passed:=passed+1; END;
  PERFORM set_config('request.jwt.claims',jsonb_set(claims,'{session_id}',to_jsonb(bogus))::text,true);
  IF public.ff_step12_session_valid() IS DISTINCT FROM false THEN RAISE EXCEPTION 'FAIL: unrelated session accepted'; END IF;
  passed:=passed+1;
  PERFORM set_config('request.jwt.claims',(claims-'session_id')::text,true);
  IF public.ff_step12_session_valid() IS DISTINCT FROM false THEN RAISE EXCEPTION 'FAIL: absent session accepted'; END IF;
  passed:=passed+1;
  PERFORM set_config('request.jwt.claims',jsonb_set(claims,'{session_id}','"malformed"')::text,true);
  IF public.ff_step12_session_valid() IS DISTINCT FROM false THEN RAISE EXCEPTION 'FAIL: malformed session accepted'; END IF;
  passed:=passed+1;
  PERFORM set_config('request.jwt.claims',claims::text,true);
  EXECUTE 'RESET ROLE';
  UPDATE auth.sessions SET not_after=statement_timestamp()-interval '1 second' WHERE id=sid AND user_id=actor;
  EXECUTE 'SET LOCAL ROLE authenticated';
  IF public.ff_step12_session_valid() IS DISTINCT FROM false THEN RAISE EXCEPTION 'FAIL: expired session accepted'; END IF;
  passed:=passed+1;
  EXECUTE 'RESET ROLE';
  RAISE EXCEPTION USING ERRCODE='PZ001',MESSAGE='intentional rollback of synthetic nonmanager session fixtures';
 EXCEPTION WHEN SQLSTATE 'PZ001' THEN
  IF SQLERRM IS DISTINCT FROM 'intentional rollback of synthetic nonmanager session fixtures' OR passed<>12 THEN RAISE EXCEPTION 'unexpected rollback marker or count: %',passed; END IF;
 END;
 IF EXISTS(SELECT 1 FROM auth.users WHERE id=actor) OR EXISTS(SELECT 1 FROM auth.sessions WHERE id=sid)
 OR (SELECT count(*) FROM auth.users)<>before_users OR (SELECT count(*) FROM auth.sessions)<>before_sessions OR (SELECT count(*) FROM public.ff_profiles)<>before_profiles
 OR (SELECT count(*) FROM public.ff47_test_runs)<>before_runs OR (SELECT count(*) FROM public.ff47_test_run_cases)<>before_cases OR (SELECT count(*) FROM public.ff47_test_audit)<>before_audit THEN RAISE EXCEPTION 'fixture residue or run change'; END IF;
END; $qa$;
SELECT 'PASS' result,12 fixture_checks,(SELECT count(*) FROM public.ff47_test_runs) existing_runs,(SELECT count(*) FROM public.ff47_test_run_cases) existing_cases,(SELECT count(*) FROM public.ff47_test_catalog WHERE active) catalog_cases;
