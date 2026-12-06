BEGIN;
-- No real branch changes. Verify exact initial snapshot, unchanged scope, and denial of an isolated unapproved active branch.
DO $qa$
DECLARE id_test uuid:=gen_random_uuid(); code_test text:='qa-ff360-'||id_test::text; h text;
BEGIN
 SELECT encode(extensions.digest(jsonb_agg(reference_code ORDER BY reference_code)::text,'sha256'),'hex') INTO h FROM ff_private.ff360_operating_branch_refs;
 IF h IS DISTINCT FROM 'ed2194253f846b948965e92cae9248e852f80651260249b7e276bc62053d07c9' OR EXISTS(SELECT 1 FROM ff_private.ff360_operating_branch_refs WHERE source_record<>4 OR source_decision<>126 OR source_code_hash IS DISTINCT FROM h) THEN RAISE EXCEPTION 'reference snapshot mismatch';END IF;
 IF EXISTS(SELECT 1 FROM public.ff_branches b WHERE ff_private.ff360_is_operating_branch(b.id) IS DISTINCT FROM (b.active AND b.code IN('cairo','sam_mall','khamseen'))) OR ff_private.ff360_is_operating_branch(NULL) IS DISTINCT FROM false THEN RAISE EXCEPTION 'initial scope changed';END IF;
 INSERT INTO public.ff_branches(id,code,name,active) VALUES(id_test,code_test,'QA isolated branch',true);
 IF ff_private.ff360_is_operating_branch(id_test) IS DISTINCT FROM false THEN RAISE EXCEPTION 'unapproved active branch was admitted';END IF;
 IF EXISTS(SELECT 1 FROM pg_roles r WHERE r.rolname IN('anon','authenticated','service_role') AND (has_table_privilege(r.oid,'ff_private.ff360_operating_branch_refs','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') OR has_function_privilege(r.oid,'ff_private.ff360_is_operating_branch(uuid)','EXECUTE'))) THEN RAISE EXCEPTION 'scope registry exposed';END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_class WHERE oid='ff_private.ff360_operating_branch_refs'::regclass AND relrowsecurity AND relowner='postgres'::regrole) THEN RAISE EXCEPTION 'reference protection missing';END IF;
END $qa$;
ROLLBACK;
