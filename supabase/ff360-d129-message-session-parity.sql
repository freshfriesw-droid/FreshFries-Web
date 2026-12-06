BEGIN;
DO $guard$
DECLARE f record;d text;patched text;old_acl aclitem[];old_owner oid;old_vol "char";old_def boolean;old_config text[];anchor text;check_sql constant text:=' IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION ''جلسة غير صالحة'' USING ERRCODE=''42501'';END IF;';
BEGIN
 IF md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'session baseline changed';END IF;
 FOR f IN SELECT * FROM (VALUES
 ('public.ff_a11_message_history(integer)','e3a80b3b5fccdf98c48460ce010a0195',NULL::text),
('public.ff_a11_message_preview(text,uuid,text,uuid[])','d5d34a59d8e743fdb2b7f4bc46dae86a',NULL::text),
('public.ff_a11_message_send(text,text,text,uuid,text,uuid[],uuid[],boolean,text)','d4126aa4492a3da73a8e33346ebc9134','PERFORM pg_advisory_xact_lock(hashtext(''ff39-send-''||coalesce(v_uid::text,'''')));'),
('public.ff_a11_message_state(uuid,text)','9c88e8cb280db595a7f474efbb42e0b4','SELECT * INTO m FROM public.ff39_messages WHERE id=p_id FOR UPDATE;'),
('public.ff_a11_message_template_save(text,text,text,text,text,boolean)','86338717d8da779b6c69d754c71a441b','PERFORM pg_advisory_xact_lock(hashtext(''a11-template-''||auth.uid()::text));'),
('public.ff_a11_message_template_delete(uuid)','d66c02da232d97fa3ce3794e13ae398c',NULL::text),
('public.ff_a11_message_access()','59883a8db3ec92f75f2c02950b85f737',NULL::text),
('public.ff_a11_message_templates()','096d645084f1cc3576612e1f95a12dad',NULL::text)
 ) x(signature,digest,anchor_text) LOOP
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature);
 IF d IS NULL OR md5(d)<>f.digest THEN RAISE EXCEPTION 'routine baseline changed: %',f.signature;END IF;
 IF f.signature='public.ff_a11_message_access()' THEN
   anchor:='SELECT jsonb_build_object(';
   IF (length(d)-length(replace(d,anchor,'')))/length(anchor)<>1 THEN RAISE EXCEPTION 'access anchor mismatch';END IF;
   patched:=replace(d,anchor,'SELECT CASE WHEN public.ff_step12_session_valid() THEN jsonb_build_object(');
   IF position(chr(10)||'$function$' in patched)=0 THEN RAISE EXCEPTION 'access terminator missing';END IF;
   patched:=replace(patched,chr(10)||'$function$',' ELSE jsonb_build_object(''manager'',false,''can_send'',false,''branches'',''[]''::jsonb,''grants'',''[]''::jsonb) END'||chr(10)||'$function$');
 ELSIF f.signature='public.ff_a11_message_templates()' THEN
   anchor:='WHERE t.owner_id=auth.uid()';
   IF (length(d)-length(replace(d,anchor,'')))/length(anchor)<>1 THEN RAISE EXCEPTION 'templates anchor mismatch';END IF;
   patched:=replace(d,anchor,anchor||' AND public.ff_step12_session_valid()');
 ELSE
   IF (length(lower(d))-length(replace(lower(d),'begin'||chr(10),'')))/length('begin'||chr(10))<>1 THEN RAISE EXCEPTION 'entry anchor mismatch: %',f.signature;END IF;
   patched:=regexp_replace(d,'begin'||chr(10),'BEGIN'||chr(10)||check_sql||chr(10),'i');
   IF f.anchor_text IS NOT NULL THEN
     anchor:=f.anchor_text;
     IF (length(patched)-length(replace(patched,anchor,'')))/length(anchor)<>1 THEN RAISE EXCEPTION 'lock anchor mismatch: %',f.signature;END IF;
     patched:=replace(patched,anchor,anchor||chr(10)||check_sql||chr(10));
   END IF;
 END IF;
 IF (length(patched)-length(replace(patched,'ff_step12_session_valid()','')))/length('ff_step12_session_valid()')<>(CASE WHEN f.anchor_text IS NULL THEN 1 ELSE 2 END) THEN RAISE EXCEPTION 'guard mismatch: %',f.signature;END IF;
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature) AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed: %',f.signature;END IF;
 END LOOP;
END $guard$;
COMMIT;
