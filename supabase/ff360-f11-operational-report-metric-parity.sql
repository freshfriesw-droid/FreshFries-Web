BEGIN;
DO $guard$
DECLARE f record;d text;patched text;old_acl aclitem[];old_owner oid;old_vol "char";old_def boolean;old_config text[];a text;b text;i int;
BEGIN
 FOR f IN SELECT * FROM (VALUES
 ('ff_private.a10_report_core(date,date,uuid,uuid,uuid,text,text,text)','0f9c608f3f3aeb7899b149023eaebd76'),
 ('public.ff40_operations_report(date,date,uuid)','959b1492b66a8c6d93adbe9bef203bfe')
 ) x(signature,digest) LOOP
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature);
 IF d IS NULL OR md5(d)<>f.digest THEN RAISE EXCEPTION 'routine baseline changed: %',f.signature;END IF;
 patched:=d;
 IF f.signature LIKE 'ff_private.%' THEN
 a:='''pending'',count(*) FILTER(WHERE status NOT IN(''delivered'',''cancelled'')),';
 b:=a||chr(10)||'   ''awaiting_assignment'',count(*) FILTER(WHERE status NOT IN(''delivered'',''cancelled'') AND delivery_driver_id IS NULL),'||chr(10)||'   ''avg_assignment_to_delivery_minutes'',round(avg(extract(epoch from(delivery_at-assigned_at))/60) FILTER(WHERE status=''delivered'' AND assigned_at IS NOT NULL AND delivery_at>=assigned_at),1),';
 IF (length(patched)-length(replace(patched,a,'')))/length(a)<>1 THEN RAISE EXCEPTION 'report totals anchor mismatch';END IF;
 patched:=replace(patched,a,b);
 ELSE
 a:='''awaiting_assignment'',NULL,''in_progress'',t->''pending''';
 b:='''awaiting_assignment'',t->''awaiting_assignment'',''in_progress'',(t->>''pending'')::bigint-(t->>''awaiting_assignment'')::bigint';
 IF (length(patched)-length(replace(patched,a,'')))/length(a)<>1 THEN RAISE EXCEPTION 'legacy count anchor mismatch';END IF;
 patched:=replace(patched,a,b);
 a:='''avg_delivery_minutes'',t->''avg_delivery_minutes''';
 b:='''avg_delivery_minutes'',t->''avg_assignment_to_delivery_minutes''';
 IF (length(patched)-length(replace(patched,a,'')))/length(a)<>1 THEN RAISE EXCEPTION 'legacy duration anchor mismatch';END IF;
 patched:=replace(patched,a,b);
 END IF;
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature) AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed: %',f.signature;END IF;
 END LOOP;
END $guard$;
COMMIT;
