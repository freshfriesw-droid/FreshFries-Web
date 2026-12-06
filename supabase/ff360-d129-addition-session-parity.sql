BEGIN;
DO $guard$
DECLARE f record;d text;patched text;old_acl aclitem[];old_owner oid;old_vol "char";old_def boolean;old_config text[];anchor text;check_sql constant text:=' IF public.ff_step12_session_valid() IS DISTINCT FROM true THEN RAISE EXCEPTION ''جلسة غير صالحة'' USING ERRCODE=''42501'';END IF;';
BEGIN
 IF md5(pg_get_functiondef('public.ff_step12_session_valid()'::regprocedure))<>'ea261f02b342e146cb03a623fdb38f79' THEN RAISE EXCEPTION 'session baseline changed';END IF;
 FOR f IN SELECT * FROM (VALUES
 ('public.ff52_regular_addition_create(uuid,jsonb)','2616e5bd314c1190925251183961131e',ARRAY['FOR UPDATE OF o,t;']),
 ('public.ff52_regular_addition_cancel(uuid,text)','979745257890c72152d25eb42b6c9c54',ARRAY['FOR UPDATE OF a,t;']),
 ('public.ff52_regular_addition_invoice(uuid,text)','9d39fe714f14c04107360a854934cad5',ARRAY['VALUES(p_addition,nullif(btrim(p_invoice),''''),auth.uid());']),
 ('public.ff38_cashier_invoice_addition(uuid)','24fad27fd56cdb64d1d2369fe6c7d022',ARRAY['FOR UPDATE;']),
 ('public.ff52_late_addition_create(uuid,jsonb)','055a1842c485a2cfbb299b5e003fda26',ARRAY['FOR UPDATE OF o,t;']),
 ('public.ff52_late_cancel(uuid,text)','f412e71e49b3baee6d25e04805134740',ARRAY['FOR UPDATE OF x;']),
 ('public.ff52_late_driver_decide(uuid,boolean,text)','0362469d697cc8f70461804e28617420',ARRAY['WHERE addition_id=p_addition FOR UPDATE;','FOR UPDATE OF t;']),
 ('public.ff52_late_driver_pickup(uuid)','137bebbf83a2a6511d74ae051f70a4ac',ARRAY['WHERE addition_id=p_addition FOR UPDATE;','FOR UPDATE OF t;']),
 ('public.ff52_late_invoice(uuid,text)','3bf673d28d9cf4431077d83ecef27dbe',ARRAY['FOR UPDATE OF c,t;'])
 ) x(signature,digest,anchors) LOOP
 SELECT pg_get_functiondef(p.oid),p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig INTO d,old_acl,old_owner,old_vol,old_def,old_config FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature);
 IF d IS NULL OR md5(d)<>f.digest OR (length(lower(d))-length(replace(lower(d),'begin'||chr(10),'')))/length('begin'||chr(10))<>1 THEN RAISE EXCEPTION 'routine baseline changed: %',f.signature;END IF;
 patched:=regexp_replace(d,'begin'||chr(10),'BEGIN'||chr(10)||check_sql||chr(10),'i');
 FOREACH anchor IN ARRAY f.anchors LOOP
 IF (length(patched)-length(replace(patched,anchor,'')))/length(anchor)<>(CASE WHEN f.signature='public.ff38_cashier_invoice_addition(uuid)' THEN 3 ELSE 1 END) THEN RAISE EXCEPTION 'lock anchor mismatch: %',f.signature;END IF;
 patched:=replace(patched,anchor,anchor||chr(10)||check_sql||chr(10));
 END LOOP;
 IF (length(patched)-length(replace(patched,'ff_step12_session_valid()','')))/length('ff_step12_session_valid()')<>(CASE WHEN f.signature='public.ff38_cashier_invoice_addition(uuid)' THEN 4 ELSE 1+cardinality(f.anchors) END) THEN RAISE EXCEPTION 'guard mismatch: %',f.signature;END IF;
 EXECUTE patched;
 IF NOT EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid=to_regprocedure(f.signature) AND ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS NOT DISTINCT FROM ROW(old_acl,old_owner,old_vol,old_def,old_config)) THEN RAISE EXCEPTION 'routine attributes changed: %',f.signature;END IF;
 END LOOP;
END $guard$;
COMMIT;
