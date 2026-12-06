BEGIN;
-- Preserve approved atomic/reward entrypoints; close obsolete direct creation.
DO $guard$
DECLARE f record;d text;patched text;old_acl aclitem[];old_owner oid;old_vol "char";old_def boolean;old_config text[];
BEGIN
 IF md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'session baseline changed';END IF;
 FOR f IN SELECT * FROM (VALUES
 ('public.ff49_create_reservation(uuid,text,text,timestamp with time zone,jsonb,text)','6086174ce9ebf96fac5fbae90ecbffc5'),
 ('public.ff49_reservation_transition(uuid,text,text)','0b7083723e43e9b555a7ba88a10793bc'),
 ('public.ff_reward_redeem(text,uuid,text,text,numeric,text,uuid,boolean)','1ad742d7e83d87a12a58be0caf1b28e7')
 ) x(signature,digest) LOOP
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature);
 IF d IS NULL OR md5(d)<>f.digest OR (length(d)-length(replace(d,'BEGIN'||chr(10),'')))/length('BEGIN'||chr(10))<>1 THEN RAISE EXCEPTION 'routine baseline changed: %',f.signature;END IF;
 patched:=replace(d,'BEGIN'||chr(10),'BEGIN'||chr(10)||' IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION ''جلسة غير صالحة'' USING ERRCODE=''42501'';END IF;'||chr(10));
 IF f.signature='public.ff49_reservation_transition(uuid,text,text)' THEN
 patched:=replace(patched,'WHERE id=p_id FOR UPDATE;','WHERE id=p_id FOR UPDATE;'||chr(10)||' IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION ''جلسة غير صالحة'' USING ERRCODE=''42501'';END IF;');
 ELSIF f.signature='public.ff_reward_redeem(text,uuid,text,text,numeric,text,uuid,boolean)' THEN
 patched:=replace(patched,'WHERE code=upper(btrim(p_code)) FOR UPDATE;','WHERE code=upper(btrim(p_code)) FOR UPDATE;'||chr(10)||' IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION ''جلسة غير صالحة'' USING ERRCODE=''42501'';END IF;');
 END IF;
 IF (length(patched)-length(replace(patched,'ff_step12_session_valid()','')))/length('ff_step12_session_valid()')<>(CASE WHEN f.signature LIKE '%create_reservation%' THEN 1 ELSE 2 END) THEN RAISE EXCEPTION 'guard mismatch: %',f.signature;END IF;
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature) AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed: %',f.signature;END IF;
 END LOOP;
END $guard$;
REVOKE EXECUTE ON FUNCTION public.ff49_create_reservation(uuid,text,text,timestamptz,jsonb,text) FROM PUBLIC,anon,authenticated;
COMMIT;
