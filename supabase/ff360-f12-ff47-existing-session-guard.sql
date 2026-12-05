-- F12: enforce the existing STEP12 session guard in five FF47 test RPCs.
-- No grant, data change or new privilege. Exact old-definition fingerprint guard.
DO $migration$
DECLARE r record; f oid; before_def text; after_def text; before_acl aclitem[]; before_owner oid;
BEGIN
 IF to_regprocedure('public.ff_step12_session_valid()') IS NULL THEN RAISE EXCEPTION 'required existing session guard missing'; END IF;
 FOR r IN SELECT * FROM (VALUES ('public.ff47_test_case_save(uuid,text,text,text)','767b57c9e8b24360b680497bb6b31883'),
('public.ff47_test_run_create(text,text)','5898421bcd317b080ed75123b9b79370'),
('public.ff47_test_run_detail(uuid)','f78e1dddf2ae5103c8cea80edc9db2da'),
('public.ff47_test_run_set_state(uuid,text)','2f0fd2f7872a7b311fa234ba67f838cf'),
('public.ff47_test_runs_list()','0ebee1de0362f1f4336eef021cc5d20b')) t(signature,expected_md5)
 LOOP
  f:=to_regprocedure(r.signature);
  IF f IS NULL THEN RAISE EXCEPTION 'missing RPC %',r.signature; END IF;
  SELECT pg_get_functiondef(oid),proacl,proowner INTO before_def,before_acl,before_owner FROM pg_proc WHERE oid=f;
  IF md5(before_def)<>r.expected_md5 OR strpos(before_def,'IF v_actor IS NULL OR NOT EXISTS')=0 OR (length(before_def)-length(replace(before_def,'IF v_actor IS NULL OR NOT EXISTS','')))<>length('IF v_actor IS NULL OR NOT EXISTS') THEN RAISE EXCEPTION 'unexpected source baseline %',r.signature; END IF;
  after_def:=replace(before_def,'IF v_actor IS NULL OR NOT EXISTS','IF v_actor IS NULL OR public.ff_step12_session_valid() IS DISTINCT FROM true OR NOT EXISTS');
  EXECUTE after_def;
  IF NOT EXISTS(SELECT 1 FROM pg_proc WHERE oid=f AND proacl IS NOT DISTINCT FROM before_acl AND proowner=before_owner AND pg_get_functiondef(oid)=after_def) THEN RAISE EXCEPTION 'unexpected source or privileges after patch %',r.signature; END IF;
 END LOOP;
END $migration$;
