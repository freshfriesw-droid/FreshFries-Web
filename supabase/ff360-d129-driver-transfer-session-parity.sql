BEGIN;
DO $guard$
DECLARE f record;d text;patched text;old_acl aclitem[];old_owner oid;old_vol "char";old_def boolean;old_config text[];anchor text;check_sql constant text:=' IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION ''جلسة غير صالحة'' USING ERRCODE=''42501'';END IF;';
BEGIN
 IF md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'session baseline changed';END IF;
 FOR f IN SELECT * FROM (VALUES
 ('public.ff49_request_driver_transfer(uuid,uuid,text)','9d292f949b7613cc378ee988511e2f08','SELECT branch_id INTO v_branch FROM public.ff_orders WHERE id=p_order;',2),
 ('public.ff52_reassign_before_pos(uuid,uuid,text)','a96c95229fe31323b0927faff47cbdf2','select * into v_task from public.ff38_delivery_tasks where order_id=p_order for update;',3)
 ) x(signature,digest,anchor_text,guard_count) LOOP
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature);
 IF d IS NULL OR md5(d)<>f.digest OR (length(lower(d))-length(replace(lower(d),'begin'||chr(10),'')))/length('begin'||chr(10))<>1 THEN RAISE EXCEPTION 'routine baseline changed: %',f.signature;END IF;
 patched:=regexp_replace(d,'begin'||chr(10),'BEGIN'||chr(10)||check_sql||chr(10),'i');
 anchor:=f.anchor_text;
 IF (length(patched)-length(replace(patched,anchor,'')))/length(anchor)<>1 THEN RAISE EXCEPTION 'lock anchor mismatch: %',f.signature;END IF;
 patched:=replace(patched,anchor,anchor||chr(10)||check_sql||chr(10));
 IF f.guard_count=3 THEN
 anchor:='for update of p;';
 IF (length(patched)-length(replace(patched,anchor,'')))/length(anchor)<>1 THEN RAISE EXCEPTION 'presence anchor mismatch';END IF;
 patched:=replace(patched,anchor,anchor||chr(10)||check_sql||chr(10));
 END IF;
 IF (length(patched)-length(replace(patched,'ff_step12_session_valid()','')))/length('ff_step12_session_valid()')<>f.guard_count THEN RAISE EXCEPTION 'guard mismatch: %',f.signature;END IF;
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature) AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed: %',f.signature;END IF;
 END LOOP;
END $guard$;
COMMIT;
