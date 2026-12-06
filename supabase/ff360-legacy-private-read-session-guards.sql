BEGIN;
-- F6/F11/F12 D125-D128: preserve the existing interactive read contracts.
DO $guard$
DECLARE f record;d text;patched text;old_acl aclitem[];old_owner oid;old_vol "char";old_def boolean;old_config text[];
BEGIN
 IF md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'session predicate changed';END IF;
 FOR f IN SELECT * FROM (VALUES
 ('public.ff51_customer_notes_list(text)','cd62a9f586f93214f95bdf25621ac1eb'),
 ('public.ff52_admin_route_list()','8b247bd69160c293439f6d198305467b'),
 ('public.ff_a10_reporting_center(date,date,uuid,uuid,uuid,text,text,text)','7990d7c2a1fe94e23d5d3de342680a53')
 ) AS v(signature,digest) LOOP
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature);
 IF d IS NULL OR md5(d)<>f.digest OR (length(d)-length(replace(d,'BEGIN','')))/5<>1 THEN RAISE EXCEPTION 'unexpected baseline: %',f.signature;END IF;
 patched:=replace(d,'BEGIN','BEGIN IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION ''جلسة غير صالحة'' USING ERRCODE=''42501''; END IF;');
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature) AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine properties changed: %',f.signature;END IF;
 END LOOP;
END $guard$;
COMMIT;
