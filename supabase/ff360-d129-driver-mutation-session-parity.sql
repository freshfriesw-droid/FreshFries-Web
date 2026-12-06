BEGIN;
DO $guard$
DECLARE f record;d text;patched text;old_acl aclitem[];old_owner oid;old_vol "char";old_def boolean;old_config text[];anchor text;check_sql constant text:=' IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION ''جلسة غير صالحة'' USING ERRCODE=''42501'';END IF;';
BEGIN
 IF md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'session baseline changed';END IF;
 FOR f IN SELECT * FROM (VALUES
 ('public.ff38_driver_reply(uuid,boolean,text)','885f6d02d65125b432fa9e73d0b8df2a','SELECT * INTO v_offer FROM public.ff38_dispatch_offers WHERE id=p_offer AND order_id=v_order_id FOR UPDATE;',3),
 ('public.ff38_driver_progress(uuid,text)','30d4d5f22793e0f9f319100166fbbfe4','select * into v_task from public.ff38_delivery_tasks where order_id=p_order for update;',2)
 ) x(signature,digest,anchor_text,guard_count) LOOP
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature);
 IF d IS NULL OR md5(d)<>f.digest OR (length(lower(d))-length(replace(lower(d),'begin'||chr(10),'')))/length('begin'||chr(10))<>1 THEN RAISE EXCEPTION 'routine baseline changed: %',f.signature;END IF;
 patched:=regexp_replace(d,'begin'||chr(10),'BEGIN'||chr(10)||check_sql||chr(10),'i');
 anchor:=f.anchor_text;
 IF (length(patched)-length(replace(patched,anchor,'')))/length(anchor)<>1 THEN RAISE EXCEPTION 'lock anchor mismatch: %',f.signature;END IF;
 patched:=replace(patched,anchor,anchor||chr(10)||check_sql||chr(10));
 IF f.guard_count=3 THEN
 anchor:=substring(patched from $re$AND last_seen_at > now\(\)-interval '90 seconds'[[:space:]]+FOR UPDATE;$re$);
 IF anchor IS NULL OR (length(patched)-length(replace(patched,anchor,'')))/length(anchor)<>1 THEN RAISE EXCEPTION 'presence lock mismatch';END IF;
 patched:=replace(patched,anchor,anchor||chr(10)||check_sql||chr(10));
 END IF;
 IF (length(patched)-length(replace(patched,'ff_step12_session_valid()','')))/length('ff_step12_session_valid()')<>f.guard_count THEN RAISE EXCEPTION 'guard mismatch: %',f.signature;END IF;
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature) AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed: %',f.signature;END IF;
 END LOOP;
END $guard$;
COMMIT;
