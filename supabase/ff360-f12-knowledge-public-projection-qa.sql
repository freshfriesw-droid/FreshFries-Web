-- F12 read-only Knowledge Hub public projection and private ACL acceptance.
-- Run against the Knowledge Hub only, as the existing administrator.
-- No grants, writes, role impersonation, offer activation or price changes.
DO $qa$
DECLARE n integer; bad integer; menu jsonb; options jsonb; expected_keys text[];
BEGIN
 IF to_regnamespace('kh') IS NULL OR to_regprocedure('public.ff_public_menu_live()') IS NULL
 THEN RAISE EXCEPTION 'F12 Knowledge Hub source not present';END IF;
 SELECT count(*),count(*) FILTER (WHERE NOT c.relrowsecurity) INTO n,bad
 FROM pg_class c JOIN pg_namespace ns ON ns.oid=c.relnamespace
 WHERE ns.nspname='kh' AND c.relkind IN ('r','p');
 IF n<35 OR bad<>0 THEN RAISE EXCEPTION 'F12 Knowledge Hub RLS boundary changed';END IF;
 IF (SELECT count(*) FROM pg_roles WHERE rolname IN ('anon','authenticated','service_role'))<>3 OR EXISTS(
 SELECT FROM pg_roles r WHERE r.rolname IN ('anon','authenticated','service_role') AND
 (has_schema_privilege(r.rolname,'kh','USAGE') OR has_schema_privilege(r.rolname,'kh','CREATE') OR
 EXISTS(SELECT FROM pg_class c JOIN pg_namespace ns ON ns.oid=c.relnamespace WHERE ns.nspname='kh' AND
 CASE WHEN c.relkind IN ('r','p','v','m') THEN has_table_privilege(r.rolname,c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') OR has_any_column_privilege(r.rolname,c.oid,'SELECT,INSERT,UPDATE,REFERENCES')
 WHEN c.relkind='S' THEN has_sequence_privilege(r.rolname,c.oid,'USAGE,SELECT,UPDATE') ELSE false END) OR
 EXISTS(SELECT FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace WHERE ns.nspname='kh' AND has_function_privilege(r.rolname,p.oid,'EXECUTE'))))
 THEN RAISE EXCEPTION 'F12 Knowledge Hub private client ACL boundary changed';END IF;
 IF (SELECT array_agg(p.oid::regprocedure::text ORDER BY p.oid::regprocedure::text)
 FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace WHERE ns.nspname='public' AND p.prosecdef AND has_function_privilege('anon',p.oid,'EXECUTE'))
 IS DISTINCT FROM ARRAY['ff_public_menu_live()','ff_public_menu_v14()']::text[]
 THEN RAISE EXCEPTION 'F12 unreviewed public menu RPC';END IF;
 IF EXISTS(SELECT FROM pg_proc p WHERE p.oid IN ('public.ff_public_menu_live()'::regprocedure,'public.ff_public_menu_v14()'::regprocedure)
 AND (NOT p.prosecdef OR NOT coalesce('search_path=pg_catalog'=ANY(p.proconfig),false)))
 THEN RAISE EXCEPTION 'F12 public menu search_path boundary changed';END IF;
 menu:=public.ff_public_menu_live();options:=menu->'options';
 IF jsonb_typeof(menu) IS DISTINCT FROM 'object' OR (menu-ARRAY['version','options','addonSkus','rules','onionOptions','offers','allergyStatus','note','serverNow'])<>'{}'::jsonb
 OR NOT(menu ?& ARRAY['version','options','addonSkus','rules','onionOptions','offers','allergyStatus','note','serverNow'])
 OR menu->>'allergyStatus' IS DISTINCT FROM 'hidden' OR jsonb_typeof(options) IS DISTINCT FROM 'object' OR options='{}'::jsonb OR jsonb_typeof(menu->'offers') IS DISTINCT FROM 'array'
 THEN RAISE EXCEPTION 'F12 menu public projection invalid';END IF;
 expected_keys:=ARRAY['sku','name','desc','badge','components','allergy','requiresMeal','linkAddonIds','unit','price','available'];
 IF EXISTS(SELECT FROM jsonb_each(options) e WHERE jsonb_typeof(e.value) IS DISTINCT FROM 'object' OR NOT(e.value ?& expected_keys) OR e.value-expected_keys<>'{}'::jsonb OR e.value->'components' IS DISTINCT FROM 'null'::jsonb OR e.value->'allergy' IS DISTINCT FROM 'null'::jsonb)
 THEN RAISE EXCEPTION 'F12 menu option projection or hidden data boundary changed';END IF;
 expected_keys:=ARRAY['id','sku','name','desc','price','startsAt','endsAt','branches','items','imagePath'];
 IF EXISTS(SELECT FROM jsonb_array_elements(menu->'offers') e WHERE jsonb_typeof(e.value) IS DISTINCT FROM 'object' OR NOT(e.value ?& expected_keys) OR e.value-expected_keys<>'{}'::jsonb)
 THEN RAISE EXCEPTION 'F12 public offer projection changed';END IF;
END $qa$;
SELECT 'PASS: F12 Knowledge Hub private ACL and public menu projection' AS result,
 (SELECT count(*) FROM pg_class c JOIN pg_namespace ns ON ns.oid=c.relnamespace WHERE ns.nspname='kh' AND c.relkind IN ('r','p')) AS protected_tables,
 (SELECT count(*) FROM jsonb_object_keys(public.ff_public_menu_live()->'options')) AS public_options,
 jsonb_array_length(public.ff_public_menu_live()->'offers') AS active_public_offers;
