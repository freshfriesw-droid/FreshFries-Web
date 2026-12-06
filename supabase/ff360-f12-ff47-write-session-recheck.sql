-- F12/D129/D135: existing FF47 write RPCs; no new grants or business data changes.
-- Revalidate after lock waits, before idempotent replies, and after audit writes.
DO $migration$
DECLARE r record; f oid; original text; revised text; a text; b text; saved_acl aclitem[]; saved_owner oid; saved_config text[]; saved_volatility "char"; saved_definer boolean;
BEGIN
 IF md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure)) IS DISTINCT FROM 'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'FF47 session guard baseline changed'; END IF;
 FOR r IN SELECT * FROM (VALUES
('public.ff47_test_case_save(uuid,text,text,text)','da6e90b755b59506a9b7736ccf97956a','IF v_old_state IS NOT DISTINCT FROM p_state','IF v_actor IS DISTINCT FROM auth.uid() OR v_actor IS NULL OR public.ff_step12_session_valid() IS DISTINCT FROM true OR NOT EXISTS (SELECT 1 FROM public.ff_profiles WHERE user_id=v_actor AND role=''manager'' AND active=true) THEN RAISE EXCEPTION ''صلاحية المدير العام مطلوبة'' USING ERRCODE=''42501''; END IF;
 IF v_old_state IS NOT DISTINCT FROM p_state','RETURN pg_catalog.jsonb_build_object(''saved'',true,''unchanged'',false,''state'',p_state);','IF v_actor IS DISTINCT FROM auth.uid() OR v_actor IS NULL OR public.ff_step12_session_valid() IS DISTINCT FROM true OR NOT EXISTS (SELECT 1 FROM public.ff_profiles WHERE user_id=v_actor AND role=''manager'' AND active=true) THEN RAISE EXCEPTION ''صلاحية المدير العام مطلوبة'' USING ERRCODE=''42501''; END IF;
 RETURN pg_catalog.jsonb_build_object(''saved'',true,''unchanged'',false,''state'',p_state);'),
('public.ff47_test_run_create(text,text)','97b57fdb26a5130fa5c3bd917a8c2c19','INSERT INTO public.ff47_test_runs(release_version,title,created_by)','LOCK TABLE public.ff47_test_catalog IN SHARE MODE;
 IF v_actor IS DISTINCT FROM auth.uid() OR v_actor IS NULL OR public.ff_step12_session_valid() IS DISTINCT FROM true OR NOT EXISTS (SELECT 1 FROM public.ff_profiles WHERE user_id=v_actor AND role=''manager'' AND active=true) THEN RAISE EXCEPTION ''صلاحية المدير العام مطلوبة'' USING ERRCODE=''42501''; END IF;
 INSERT INTO public.ff47_test_runs(release_version,title,created_by)','RETURN pg_catalog.jsonb_build_object(''run_id'',v_id,''cases_count'',v_count,''state'',''draft'');','IF v_actor IS DISTINCT FROM auth.uid() OR v_actor IS NULL OR public.ff_step12_session_valid() IS DISTINCT FROM true OR NOT EXISTS (SELECT 1 FROM public.ff_profiles WHERE user_id=v_actor AND role=''manager'' AND active=true) THEN RAISE EXCEPTION ''صلاحية المدير العام مطلوبة'' USING ERRCODE=''42501''; END IF;
 RETURN pg_catalog.jsonb_build_object(''run_id'',v_id,''cases_count'',v_count,''state'',''draft'');'),
('public.ff47_test_run_set_state(uuid,text)','51e495d770a0fe3ea05acd63812c2d55','IF v_old=p_state THEN RETURN','IF v_actor IS DISTINCT FROM auth.uid() OR v_actor IS NULL OR public.ff_step12_session_valid() IS DISTINCT FROM true OR NOT EXISTS (SELECT 1 FROM public.ff_profiles WHERE user_id=v_actor AND role=''manager'' AND active=true) THEN RAISE EXCEPTION ''صلاحية المدير العام مطلوبة'' USING ERRCODE=''42501''; END IF;
 IF v_old=p_state THEN RETURN','RETURN pg_catalog.jsonb_build_object(''saved'',true,''state'',p_state);','IF v_actor IS DISTINCT FROM auth.uid() OR v_actor IS NULL OR public.ff_step12_session_valid() IS DISTINCT FROM true OR NOT EXISTS (SELECT 1 FROM public.ff_profiles WHERE user_id=v_actor AND role=''manager'' AND active=true) THEN RAISE EXCEPTION ''صلاحية المدير العام مطلوبة'' USING ERRCODE=''42501''; END IF;
 RETURN pg_catalog.jsonb_build_object(''saved'',true,''state'',p_state);')
 ) t(signature,digest,anchor1,replacement1,anchor2,replacement2)
 LOOP
  f:=to_regprocedure(r.signature);
  IF f IS NULL THEN RAISE EXCEPTION 'missing existing FF47 RPC %',r.signature; END IF;
  SELECT pg_get_functiondef(oid),proacl,proowner,proconfig,provolatile,prosecdef INTO original,saved_acl,saved_owner,saved_config,saved_volatility,saved_definer FROM pg_proc WHERE oid=f;
  IF md5(original) IS DISTINCT FROM r.digest THEN RAISE EXCEPTION 'FF47 baseline changed %',r.signature; END IF;
  revised:=original;
  FOR a,b IN SELECT * FROM (VALUES (r.anchor1,r.replacement1),(r.anchor2,r.replacement2)) q(anchor,replacement)
  LOOP
   IF length(revised)-length(replace(revised,a,''))<>length(a) THEN RAISE EXCEPTION 'FF47 patch anchor mismatch %',r.signature; END IF;
   revised:=replace(revised,a,b);
  END LOOP;
  EXECUTE revised;
  IF NOT EXISTS(SELECT 1 FROM pg_proc WHERE oid=f AND pg_get_functiondef(oid)=revised AND ROW(proacl,proowner,proconfig,provolatile,prosecdef) IS NOT DISTINCT FROM ROW(saved_acl,saved_owner,saved_config,saved_volatility,saved_definer)) THEN RAISE EXCEPTION 'FF47 patch changed privileges or source %',r.signature; END IF;
 END LOOP;
END $migration$;
