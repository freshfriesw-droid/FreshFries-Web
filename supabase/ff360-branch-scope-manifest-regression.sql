BEGIN;
-- Synthetic branch registry fixture only; never manufacture a GM identity or session.
DO $qa$
DECLARE test_id uuid:=gen_random_uuid();test_code text:='qa-ff360-'||test_id::text; b record; v jsonb; baseline jsonb; expected int; fixture_hash text;
BEGIN
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'requires unbound connection';END IF;
 IF ff_private.ff360_center_envelope(NULL,'{}') IS NOT NULL THEN RAISE EXCEPTION 'anonymous center accepted';END IF;
 BEGIN PERFORM ff_private.ff360_dashboard_read(NULL);RAISE EXCEPTION 'anonymous dashboard accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_dashboard_snapshot_internal(NULL);RAISE EXCEPTION 'anonymous snapshot accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname IN ('anon','authenticated','service_role') AND has_function_privilege(oid,'ff_private.ff360_branch_scope_manifest(uuid)','EXECUTE')) THEN RAISE EXCEPTION 'private manifest exposed';END IF;
 SELECT count(*)::int,jsonb_agg(jsonb_build_object('branch_id',branch_id,'branch_code',reference_code) ORDER BY reference_code) INTO expected,baseline FROM ff_private.ff360_operating_branch_refs;
 IF expected<1 OR ff_private.ff360_branch_scope_manifest(NULL) IS DISTINCT FROM baseline THEN RAISE EXCEPTION 'global manifest mismatch';END IF;
 FOR b IN SELECT * FROM ff_private.ff360_operating_branch_refs LOOP
  IF ff_private.ff360_branch_scope_manifest(b.branch_id) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('branch_id',b.branch_id,'branch_code',b.reference_code)) THEN RAISE EXCEPTION 'selected manifest mismatch';END IF;
 END LOOP;
 INSERT INTO public.ff_branches(id,code,name,active) VALUES(test_id,test_code,'QA isolated branch',true);
 IF ff_private.ff360_branch_scope_manifest(test_id) IS NOT NULL OR ff_private.ff360_branch_scope_manifest(NULL) IS DISTINCT FROM baseline THEN RAISE EXCEPTION 'unapproved branch admitted';END IF;
 -- Synthetic reference row and code hash for the hypothetical expanded scope, rolled back.
 SELECT encode(extensions.digest(jsonb_agg(code ORDER BY code)::text,'sha256'),'hex') INTO fixture_hash FROM (SELECT reference_code code FROM ff_private.ff360_operating_branch_refs UNION ALL SELECT test_code) codes;
 INSERT INTO ff_private.ff360_operating_branch_refs(branch_id,reference_code,source_record,source_decision,source_code_hash)
 SELECT test_id,test_code,source_record,source_decision,fixture_hash FROM ff_private.ff360_operating_branch_refs LIMIT 1;
 v:=ff_private.ff360_branch_scope_manifest(NULL);
 IF jsonb_array_length(v) IS DISTINCT FROM expected+1 OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(v) x WHERE x->>'branch_id'=test_id::text AND x->>'branch_code'=test_code) THEN RAISE EXCEPTION 'dynamic count failed';END IF;
 UPDATE public.ff_branches SET active=false WHERE id=test_id;
 IF ff_private.ff360_branch_scope_manifest(NULL) IS NOT NULL OR ff_private.ff360_branch_scope_manifest(test_id) IS NOT NULL THEN RAISE EXCEPTION 'incomplete registry admitted';END IF;
END $qa$;
ROLLBACK;
