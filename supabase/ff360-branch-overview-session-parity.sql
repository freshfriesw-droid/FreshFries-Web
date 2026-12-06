BEGIN;
-- F3/F9/F12: preserve the branch-manager overview and extend its existing session denial.
DO $guard$
DECLARE d text; patched text; old_acl aclitem[]; old_owner oid; old_vol "char"; old_def boolean; old_config text[];
BEGIN
 IF md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'session baseline changed';END IF;
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid='public.ff360_branch_manager_overview()'::regprocedure;
 IF md5(d)<>'1a6977aee785377bedb9450b44b65bf3' OR (length(d)-length(replace(d,'BEGIN','')))/5<>2 THEN RAISE EXCEPTION 'branch overview baseline changed';END IF;
 patched:=replace(d,'BEGIN'||chr(10)||' BEGIN sid','BEGIN'||chr(10)||' IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RETURN NULL;END IF;'||chr(10)||' BEGIN sid');
 IF patched=d THEN RAISE EXCEPTION 'session guard not inserted';END IF;
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid='public.ff360_branch_manager_overview()'::regprocedure AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed';END IF;
END $guard$;
COMMIT;
