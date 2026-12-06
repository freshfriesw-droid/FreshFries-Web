BEGIN;
DO $guard$
DECLARE f record;d text;patched text;old_acl aclitem[];old_owner oid;old_vol "char";old_def boolean;old_config text[];anchor text;check_sql constant text:=' IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION ''جلسة غير صالحة'' USING ERRCODE=''42501'';END IF;';
BEGIN
 IF md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'session baseline changed';END IF;
 FOR f IN SELECT * FROM (VALUES
 ('public.ff51_customer_directory(text,integer)','81e41629a5601c3d3d2fb10d4736472b',NULL::text,1),
('public.ff51_customer_note_add(text,text)','5a481fa0900c9934af2321f2eee7656d',NULL::text,1),
('public.ff_a02_customer_history(text)','7fe1d05473c8416a3bb34aaa1c53f519',NULL::text,1),
('public.ff_order_customer_read(uuid)','2cbabcff62b25758599cdadeaff11e9f',NULL::text,1),
('public.ff_order_customer_edit(uuid,text,text,text,text,text)','f961db57ccb50fd26f6bcc2753196612','SELECT * INTO v_order FROM public.ff_orders WHERE id=p_order FOR UPDATE;',2),
('public.ff_order_customer_edit_with_note(uuid,text,text,text,text,text,text)','d16d947bed8032cadabb9d0617fc2b68',NULL::text,1)
 ) x(signature,digest,anchor_text,begins) LOOP
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature);
 IF d IS NULL OR md5(d)<>f.digest OR (length(lower(d))-length(replace(lower(d),'begin'||chr(10),'')))/length('begin'||chr(10))<>f.begins THEN RAISE EXCEPTION 'routine baseline changed: %',f.signature;END IF;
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
