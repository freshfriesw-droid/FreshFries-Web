-- FF360 F12: read-only isolation and public RPC boundary checks.
-- Run the same script separately in the existing Knowledge Hub and operating development DBs.
-- SQL SET LOCAL ROLE is not a real HTTP/JWT login or full endpoint security audit.
DO $qa$
DECLARE private_schema text; expected text[]; actual text[]; appearance jsonb; blocked boolean:=false; unexpected integer; menu jsonb; opt jsonb;
BEGIN
 IF to_regnamespace('kh') IS NOT NULL AND to_regnamespace('ff_private') IS NULL THEN
  private_schema:='kh';
  expected:=ARRAY['ff_public_menu_live','ff_public_menu_v14'];
 ELSIF to_regnamespace('ff_private') IS NOT NULL AND to_regnamespace('kh') IS NULL THEN
  private_schema:='ff_private';
  expected:=ARRAY['ff_a07_public_appearance','ff_step06_public_content'];
 ELSE
  RAISE EXCEPTION 'unexpected FF360 database identity';
 END IF;
 IF has_schema_privilege('anon',private_schema,'USAGE') OR has_schema_privilege('authenticated',private_schema,'USAGE') THEN RAISE EXCEPTION 'private schema exposed'; END IF;
 IF EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname=private_schema AND c.relkind IN ('r','p') AND (NOT c.relrowsecurity OR has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') OR has_table_privilege('authenticated',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'))) THEN RAISE EXCEPTION 'private table exposure'; END IF;
 IF EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname=private_schema AND c.relkind IN ('v','m') AND (has_table_privilege('anon',c.oid,'SELECT') OR has_table_privilege('authenticated',c.oid,'SELECT'))) THEN RAISE EXCEPTION 'private view exposure'; END IF;
 SELECT array_agg(p.proname::text ORDER BY p.proname) INTO actual FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.prosecdef AND has_function_privilege('anon',p.oid,'EXECUTE');
 IF actual IS DISTINCT FROM expected THEN RAISE EXCEPTION 'anonymous public definer allowlist changed'; END IF;
 IF EXISTS(SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.prosecdef AND has_function_privilege('anon',p.oid,'EXECUTE') AND NOT EXISTS(SELECT 1 FROM unnest(p.proconfig) t WHERE t LIKE 'search_path=%')) THEN RAISE EXCEPTION 'anonymous definer search path missing'; END IF;
 EXECUTE 'SET LOCAL ROLE anon';
 IF current_user <> 'anon' THEN RAISE EXCEPTION 'role simulation unavailable'; END IF;
 IF private_schema='ff_private' THEN
  SELECT public.ff_a07_public_appearance('login','mobile') INTO appearance;
  IF appearance IS NULL OR jsonb_typeof(appearance) IS DISTINCT FROM 'object' OR (appearance-ARRAY['pack','layout_text','style_config']) <> '{}'::jsonb THEN RAISE EXCEPTION 'unexpected public appearance shape'; END IF;
  BEGIN PERFORM public.ff_a07_public_appearance('manager','desktop'); EXCEPTION WHEN invalid_parameter_value THEN blocked:=true; END;
  IF NOT blocked THEN RAISE EXCEPTION 'private appearance screen accepted'; END IF;
  SELECT count(*) INTO unexpected FROM public.ff_step06_public_content('manager');
  IF unexpected<>0 THEN RAISE EXCEPTION 'private screen content leaked'; END IF;
 ELSE
  SELECT public.ff_public_menu_live() INTO menu;
  IF menu IS NULL OR jsonb_typeof(menu->'options') IS DISTINCT FROM 'object' OR menu->>'allergyStatus' IS DISTINCT FROM 'hidden' OR NOT EXISTS(SELECT 1 FROM jsonb_each(menu->'options')) THEN RAISE EXCEPTION 'public menu contract invalid'; END IF;
  FOR opt IN SELECT value FROM jsonb_each(menu->'options') LOOP
   IF opt->'components' IS DISTINCT FROM 'null'::jsonb OR opt->'allergy' IS DISTINCT FROM 'null'::jsonb OR (opt-ARRAY['sku','name','desc','badge','components','allergy','requiresMeal','linkAddonIds','unit','price','available']) <> '{}'::jsonb THEN RAISE EXCEPTION 'private product fields exposed'; END IF;
  END LOOP;
 END IF;
 EXECUTE 'RESET ROLE';
END $qa$;
SELECT 'PASS' as result, CASE WHEN to_regnamespace('kh') IS NOT NULL THEN 'Knowledge Hub' ELSE 'LUXE' END as database_boundary;
