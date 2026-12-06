-- F7: reusable, private canonical preparation for native POS draft creation.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $guard$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_pos_create_local_draft(uuid,uuid,jsonb)'::regprocedure))<>'3b4b1a1709152f250449b1d5319cb004' OR to_regprocedure('ff_private.ff360_pos_prepare_local_rows(jsonb)') IS NOT NULL THEN RAISE EXCEPTION 'POS draft baseline changed';END IF;
END $guard$;
CREATE FUNCTION ff_private.ff360_pos_prepare_local_rows(p_rows jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path TO ''
AS $fn$
DECLARE catalog_digest text;validated int;canonical_lines jsonb;subtotal numeric;
BEGIN
 IF current_user<>'postgres' THEN RAISE EXCEPTION 'private POS preparation required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_rows) IS DISTINCT FROM 'array' OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 100 OR octet_length(p_rows::text)>250000 THEN RAISE EXCEPTION 'invalid draft request' USING ERRCODE='22023';END IF;
 IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_rows) j WHERE jsonb_typeof(j) IS DISTINCT FROM 'object' OR jsonb_typeof(j->'ff360_option_id') IS DISTINCT FROM 'string' OR jsonb_typeof(j->'ff360_sku') IS DISTINCT FROM 'string' OR jsonb_typeof(j->'qty') IS DISTINCT FROM 'number' OR jsonb_typeof(j->'price') IS DISTINCT FROM 'number' OR (j ? 'item_notes' AND jsonb_typeof(j->'item_notes') IS DISTINCT FROM 'string') OR length(coalesce(j->>'item_notes',''))>500) THEN RAISE EXCEPTION 'all POS draft rows must be canonical' USING ERRCODE='22023';END IF;
 -- Lock the same singleton that synchronization updates. Validate and capture one consistent revision.
 SELECT snapshot_hash INTO STRICT catalog_digest FROM ff_private.ff360_menu_sync_state WHERE singleton FOR SHARE;
 validated:=ff_private.ff360_validate_menu_rows(p_rows,'priced');
 IF validated<>jsonb_array_length(p_rows) THEN RAISE EXCEPTION 'canonical draft coverage mismatch' USING ERRCODE='22023';END IF;
 SELECT jsonb_agg(jsonb_build_object('option_id',j->>'ff360_option_id','sku',j->>'ff360_sku','name',j->>'name','quantity',(j->>'qty')::numeric,'unit_price',(j->>'price')::numeric,'line_total',(j->>'qty')::numeric*(j->>'price')::numeric,'notes',coalesce(j->>'item_notes',''),'meal_ref',j->>'ff360_ref','addon_id',j->>'ff360_addon_id') ORDER BY n),
 sum((j->>'qty')::numeric*(j->>'price')::numeric)
 INTO canonical_lines,subtotal FROM jsonb_array_elements(p_rows) WITH ORDINALITY e(j,n);

 IF NOT coalesce(ff_private.ff360_pos_snapshot_amount_valid(canonical_lines,subtotal,0),false) THEN RAISE EXCEPTION 'invalid canonical draft amounts' USING ERRCODE='22023';END IF;
 RETURN jsonb_build_object('catalog_hash',catalog_digest,'item_count',validated,'items_subtotal',subtotal,'lines',canonical_lines,'financial_posting',false);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_pos_prepare_local_rows(jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_pos_create_local_draft(p_request uuid, p_branch uuid, p_rows jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE actor uuid:=auth.uid(); previous ff_private.ff360_pos_drafts%ROWTYPE; created ff_private.ff360_pos_drafts%ROWTYPE; request_digest text; catalog_digest text; validated int; canonical_lines jsonb; subtotal numeric;prepared jsonb;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) OR p_branch IS NULL THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 IF p_request IS NULL THEN RAISE EXCEPTION 'invalid draft request' USING ERRCODE='22023';END IF;
 IF jsonb_typeof(p_rows) IS DISTINCT FROM 'array' OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 100 OR octet_length(p_rows::text)>250000 THEN RAISE EXCEPTION 'invalid draft request' USING ERRCODE='22023';END IF;
 IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_rows) j WHERE jsonb_typeof(j) IS DISTINCT FROM 'object' OR jsonb_typeof(j->'ff360_option_id') IS DISTINCT FROM 'string' OR jsonb_typeof(j->'ff360_sku') IS DISTINCT FROM 'string' OR jsonb_typeof(j->'qty') IS DISTINCT FROM 'number' OR jsonb_typeof(j->'price') IS DISTINCT FROM 'number' OR (j ? 'item_notes' AND jsonb_typeof(j->'item_notes') IS DISTINCT FROM 'string') OR length(coalesce(j->>'item_notes',''))>500) THEN RAISE EXCEPTION 'all POS draft rows must be canonical' USING ERRCODE='22023';END IF;
 request_digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'rows',p_rows)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-pos-draft:'||p_request::text,0));
 SELECT * INTO previous FROM ff_private.ff360_pos_drafts WHERE request_id=p_request;
 IF FOUND THEN
  IF previous.created_by IS DISTINCT FROM actor OR previous.branch_id IS DISTINCT FROM p_branch OR previous.request_hash IS DISTINCT FROM request_digest THEN RAISE EXCEPTION 'draft idempotency conflict' USING ERRCODE='23505';END IF;
  RETURN jsonb_build_object('id',previous.id,'state',previous.state,'branch_id',previous.branch_id,'business_date',previous.business_date,'item_count',previous.item_count,'items_subtotal',previous.items_subtotal,'catalog_hash',previous.catalog_hash,'lines',previous.lines,'reused',true,'financial_posting',false);
 END IF;
 prepared:=ff_private.ff360_pos_prepare_local_rows(p_rows);
 catalog_digest:=prepared->>'catalog_hash';validated:=(prepared->>'item_count')::integer;canonical_lines:=prepared->'lines';subtotal:=(prepared->>'items_subtotal')::numeric;
 INSERT INTO ff_private.ff360_pos_drafts(request_id,branch_id,created_by,business_date,channel,catalog_hash,request_hash,item_count,items_subtotal,lines)
 VALUES(p_request,p_branch,actor,public.ff_business_date(now()),'local',catalog_digest,request_digest,validated,subtotal,canonical_lines) RETURNING * INTO created;
 RETURN jsonb_build_object('id',created.id,'state',created.state,'branch_id',created.branch_id,'business_date',created.business_date,'item_count',created.item_count,'items_subtotal',created.items_subtotal,'catalog_hash',created.catalog_hash,'lines',created.lines,'reused',false,'financial_posting',false);
END $function$;
DO $verify$
BEGIN
 IF (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_pos_create_local_draft(uuid,uuid,jsonb)'::regprocedure)<>'{postgres=X/postgres}' OR (SELECT proacl::text FROM pg_proc WHERE oid='ff_private.ff360_pos_prepare_local_rows(jsonb)'::regprocedure)<>'{postgres=X/postgres}' THEN RAISE EXCEPTION 'Draft ACL changed';END IF;
END $verify$;
COMMIT;
