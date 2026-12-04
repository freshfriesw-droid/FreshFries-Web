-- Applied migration 20261204072502
-- F12 least-privilege hardening of two existing role predicates.
-- Both bodies already schema-qualify every application object. Preserve body, owner,
-- volatility, SECURITY DEFINER and ACL. No user, role or business data changes.
-- Recovery if independently required: ALTER FUNCTION public.ff_is_manager() SET search_path TO 'public';
-- ALTER FUNCTION public.ff_has_branch(uuid) SET search_path TO 'public';
DO $qa$
DECLARE f1 oid:='public.ff_is_manager()'::regprocedure;f2 oid:='public.ff_has_branch(uuid)'::regprocedure;before1 jsonb;before2 jsonb;after1 jsonb;after2 jsonb;denied boolean;hits integer:=0;
BEGIN
 SELECT to_jsonb(p)-'proconfig' INTO STRICT before1 FROM pg_proc p WHERE oid=f1;
 SELECT to_jsonb(p)-'proconfig' INTO STRICT before2 FROM pg_proc p WHERE oid=f2;
 IF NOT EXISTS(SELECT 1 FROM pg_proc WHERE oid=f1 AND prosecdef AND provolatile='s' AND proconfig=ARRAY['search_path=public']) OR NOT EXISTS(SELECT 1 FROM pg_proc WHERE oid=f2 AND prosecdef AND provolatile='s' AND proconfig=ARRAY['search_path=public']) THEN RAISE EXCEPTION 'unexpected role predicate baseline';END IF;hits:=hits+1;
 IF auth.uid() IS NOT NULL OR public.ff_is_manager() OR public.ff_has_branch(gen_random_uuid()) THEN RAISE EXCEPTION 'unbound role baseline unsafe';END IF;hits:=hits+1;
 ALTER FUNCTION public.ff_is_manager() SET search_path TO '';
 ALTER FUNCTION public.ff_has_branch(uuid) SET search_path TO '';
 SELECT to_jsonb(p)-'proconfig' INTO STRICT after1 FROM pg_proc p WHERE oid=f1;
 SELECT to_jsonb(p)-'proconfig' INTO STRICT after2 FROM pg_proc p WHERE oid=f2;
 IF after1 IS DISTINCT FROM before1 OR after2 IS DISTINCT FROM before2 THEN RAISE EXCEPTION 'role predicate metadata changed outside search path';END IF;hits:=hits+1;
 IF (SELECT count(*) FROM pg_proc p WHERE oid IN(f1,f2) AND proconfig=ARRAY['search_path=""'])<>2 THEN RAISE EXCEPTION 'empty search path not applied';END IF;hits:=hits+1;
 IF has_function_privilege('anon',f1,'EXECUTE') OR has_function_privilege('anon',f2,'EXECUTE') OR NOT has_function_privilege('authenticated',f1,'EXECUTE') OR NOT has_function_privilege('authenticated',f2,'EXECUTE') THEN RAISE EXCEPTION 'role predicate ACL changed';END IF;hits:=hits+1;
 EXECUTE 'SET LOCAL ROLE authenticated';
 IF current_user<>'authenticated' OR auth.uid() IS NOT NULL OR public.ff_is_manager() OR public.ff_has_branch(gen_random_uuid()) THEN RAISE EXCEPTION 'unbound authenticated role unexpectedly authorized';END IF;hits:=hits+1;
 EXECUTE 'RESET ROLE';
 IF hits<>6 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;

