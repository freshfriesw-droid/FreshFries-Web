BEGIN;
DO $guard$
DECLARE f record;d text;patched text;old_acl aclitem[];old_owner oid;old_vol "char";old_def boolean;old_config text[];anchor text;check_sql constant text:=' IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION ''جلسة غير صالحة'' USING ERRCODE=''42501'';END IF;';
BEGIN
 IF md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'session baseline changed';END IF;
 FOR f IN SELECT * FROM (VALUES
 ('public.ff41_case_create(text,text,text,uuid,uuid,text,text,text,text)','6cb860f02be46bd8f008c314500e6f4d','PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(''ff41-create-''||v_uid::text));'),
('public.ff41_case_comment(uuid,text)','9f1edca90b53f521963fe0a12430b5f6','FROM public.ff41_cases WHERE id=p_case FOR UPDATE;'),
('public.ff41_case_detail(uuid)','7c737c61a586d1cfff3c4d6e7a09b2e4',NULL::text),
('public.ff41_case_list(text,text,integer)','9f527a847d6135a250115238ad397535',NULL::text)
 ) x(signature,digest,anchor_text) LOOP
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature);
 IF d IS NULL OR md5(d)<>f.digest OR (length(lower(d))-length(replace(lower(d),'begin'||chr(10),'')))/length('begin'||chr(10))<>1 THEN RAISE EXCEPTION 'routine baseline changed: %',f.signature;END IF;
 patched:=regexp_replace(d,'begin'||chr(10),'BEGIN'||chr(10)||check_sql||chr(10),'i');
 IF f.anchor_text IS NOT NULL THEN
 anchor:=f.anchor_text;
 IF (length(patched)-length(replace(patched,anchor,'')))/length(anchor)<>1 THEN RAISE EXCEPTION 'lock anchor mismatch: %',f.signature;END IF;
 patched:=replace(patched,anchor,anchor||chr(10)||check_sql||chr(10));
 END IF;
 IF (length(patched)-length(replace(patched,'ff_step12_session_valid()','')))/length('ff_step12_session_valid()')<>(CASE WHEN f.anchor_text IS NULL THEN 1 ELSE 2 END) THEN RAISE EXCEPTION 'guard mismatch: %',f.signature;END IF;
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature) AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed: %',f.signature;END IF;
 END LOOP;
END $guard$;
COMMIT;
