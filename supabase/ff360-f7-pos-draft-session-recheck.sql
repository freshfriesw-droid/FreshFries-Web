-- F7: preserve manager-only private draft storage; revalidate after existing locks.
BEGIN;
DO $guard$ BEGIN
 IF NOT EXISTS(SELECT FROM pg_proc WHERE oid='ff_private.ff360_master_editor_authorized(uuid,uuid)'::regprocedure AND provolatile='v' AND position('s.not_after>clock_timestamp()' in pg_get_functiondef(oid))>0) THEN RAISE EXCEPTION 'PR243 dependency missing';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_manager_context(uuid)'::regprocedure))<>'441ef8fc5e10efcfb9d6eb44ffdff820' THEN RAISE EXCEPTION 'manager context baseline changed';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_pos_create_linked_draft(uuid,uuid,text,uuid)'::regprocedure))<>'7aac62d0ae8bcae0806910afbcf36308' THEN RAISE EXCEPTION 'draft baseline changed: ff360_pos_create_linked_draft';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_pos_create_local_draft(uuid,uuid,jsonb)'::regprocedure))<>'8de3bce9bae69f743363a63693606f4a' THEN RAISE EXCEPTION 'draft baseline changed: ff360_pos_create_local_draft';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_pos_draft_insert_guard()'::regprocedure))<>'1cba21c5cb87078fa2b4f49f33d84455' THEN RAISE EXCEPTION 'draft baseline changed: ff360_pos_draft_insert_guard';END IF;
 CREATE TEMP TABLE ff360_draft_scope_before ON COMMIT DROP AS SELECT oid,proacl,proowner,provolatile,prosecdef,proconfig FROM pg_proc WHERE oid IN ('ff_private.ff360_pos_create_linked_draft(uuid,uuid,text,uuid)'::regprocedure,'ff_private.ff360_pos_create_local_draft(uuid,uuid,jsonb)'::regprocedure,'ff_private.ff360_pos_draft_insert_guard()'::regprocedure);
END $guard$;
CREATE FUNCTION ff_private.ff360_pos_draft_scope_current(p_branch uuid) RETURNS boolean
 LANGUAGE plpgsql VOLATILE SET search_path TO '' AS $scope$
DECLARE claim text:=auth.jwt()->>'session_id'; actor uuid:=auth.uid();
BEGIN
 IF current_user<>'postgres' OR p_branch IS NULL OR actor IS NULL OR claim IS NULL OR claim !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN RETURN false;END IF;
 RETURN ff_private.ff360_manager_context(p_branch) IS TRUE AND ff_private.ff360_master_editor_authorized(actor,claim::uuid) IS TRUE;
END $scope$;
REVOKE ALL ON FUNCTION ff_private.ff360_pos_draft_scope_current(uuid) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_pos_create_linked_draft(p_request uuid, p_branch uuid, p_channel text, p_source uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE actor uuid:=auth.uid(); source jsonb; saved ff_private.ff360_pos_drafts%ROWTYPE; prior ff_private.ff360_pos_drafts%ROWTYPE; lines jsonb; source_digest text; request_digest text; subtotal numeric; fee numeric:=0; source_day date; item_count int;
BEGIN
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 IF p_request IS NULL OR p_source IS NULL OR p_channel IS NULL OR p_channel NOT IN ('delivery','reservation') THEN RAISE EXCEPTION 'invalid source request' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-pos-draft:'||p_request::text,0));
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 -- Source row lock coordinates with existing order/receipt mutations. Never price from the current menu.
 source:=ff_private.ff360_pos_linked_snapshot_check(p_branch,p_channel,p_source);
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 source_digest:=source->>'source_hash';request_digest:=source->>'request_hash';source_day:=(source->>'business_date')::date;item_count:=(source->>'item_count')::int;subtotal:=(source->>'items_subtotal')::numeric;fee:=(source->>'delivery_fee')::numeric;lines:=source->'lines';
 SELECT * INTO prior FROM ff_private.ff360_pos_drafts WHERE request_id=p_request;
 IF FOUND THEN
  IF prior.created_by IS DISTINCT FROM actor OR prior.request_hash IS DISTINCT FROM request_digest OR prior.source_hash IS DISTINCT FROM source_digest THEN RAISE EXCEPTION 'linked draft request conflict or source changed' USING ERRCODE='23505';END IF;
  saved:=prior;
 ELSE
  INSERT INTO ff_private.ff360_pos_drafts(request_id,branch_id,created_by,business_date,channel,request_hash,item_count,items_subtotal,lines,source_order_id,source_reservation_id,source_hash,delivery_fee)
  VALUES(p_request,p_branch,actor,source_day,p_channel,request_digest,item_count,subtotal,lines,CASE WHEN p_channel='delivery' THEN p_source END,CASE WHEN p_channel='reservation' THEN p_source END,source_digest,fee) RETURNING * INTO saved;
 END IF;
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('id',saved.id,'state',saved.state,'branch_id',saved.branch_id,'channel',saved.channel,'source_id',p_source,'business_date',saved.business_date,'items_subtotal',saved.items_subtotal,'delivery_fee',saved.delivery_fee,'total',saved.items_subtotal+saved.delivery_fee,'source_hash',saved.source_hash,'item_count',saved.item_count,'lines',saved.lines,'reused',prior.id IS NOT NULL,'financial_posting',false);
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_pos_create_local_draft(p_request uuid, p_branch uuid, p_rows jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE actor uuid:=auth.uid(); previous ff_private.ff360_pos_drafts%ROWTYPE; created ff_private.ff360_pos_drafts%ROWTYPE; request_digest text; catalog_digest text; validated int; canonical_lines jsonb; subtotal numeric;prepared jsonb;
BEGIN
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 IF p_request IS NULL THEN RAISE EXCEPTION 'invalid draft request' USING ERRCODE='22023';END IF;
 IF jsonb_typeof(p_rows) IS DISTINCT FROM 'array' OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 100 OR octet_length(p_rows::text)>250000 THEN RAISE EXCEPTION 'invalid draft request' USING ERRCODE='22023';END IF;
 IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_rows) j WHERE jsonb_typeof(j) IS DISTINCT FROM 'object' OR jsonb_typeof(j->'ff360_option_id') IS DISTINCT FROM 'string' OR jsonb_typeof(j->'ff360_sku') IS DISTINCT FROM 'string' OR jsonb_typeof(j->'qty') IS DISTINCT FROM 'number' OR jsonb_typeof(j->'price') IS DISTINCT FROM 'number' OR (j ? 'item_notes' AND jsonb_typeof(j->'item_notes') IS DISTINCT FROM 'string') OR length(coalesce(j->>'item_notes',''))>500) THEN RAISE EXCEPTION 'all POS draft rows must be canonical' USING ERRCODE='22023';END IF;
 request_digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'rows',p_rows)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-pos-draft:'||p_request::text,0));
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 SELECT * INTO previous FROM ff_private.ff360_pos_drafts WHERE request_id=p_request;
 IF FOUND THEN
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
  IF previous.created_by IS DISTINCT FROM actor OR previous.branch_id IS DISTINCT FROM p_branch OR previous.request_hash IS DISTINCT FROM request_digest THEN RAISE EXCEPTION 'draft idempotency conflict' USING ERRCODE='23505';END IF;
  RETURN jsonb_build_object('id',previous.id,'state',previous.state,'branch_id',previous.branch_id,'business_date',previous.business_date,'item_count',previous.item_count,'items_subtotal',previous.items_subtotal,'catalog_hash',previous.catalog_hash,'lines',previous.lines,'reused',true,'financial_posting',false);
 END IF;
 prepared:=ff_private.ff360_pos_prepare_local_rows(p_rows);
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 catalog_digest:=prepared->>'catalog_hash';validated:=(prepared->>'item_count')::integer;canonical_lines:=prepared->'lines';subtotal:=(prepared->>'items_subtotal')::numeric;
 INSERT INTO ff_private.ff360_pos_drafts(request_id,branch_id,created_by,business_date,channel,catalog_hash,request_hash,item_count,items_subtotal,lines)
 VALUES(p_request,p_branch,actor,public.ff_business_date(now()),'local',catalog_digest,request_digest,validated,subtotal,canonical_lines) RETURNING * INTO created;
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('id',created.id,'state',created.state,'branch_id',created.branch_id,'business_date',created.business_date,'item_count',created.item_count,'items_subtotal',created.items_subtotal,'catalog_hash',created.catalog_hash,'lines',created.lines,'reused',false,'financial_posting',false);
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_pos_draft_insert_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE h text;rows jsonb;source jsonb;
BEGIN
 IF ff_private.ff360_pos_draft_scope_current(NEW.branch_id) IS DISTINCT FROM true OR NEW.created_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'draft actor or scope mismatch' USING ERRCODE='42501';END IF;
 IF NEW.request_id IS NULL OR NEW.request_hash IS NULL OR NEW.request_hash !~ '^[0-9a-f]{64}$' OR NEW.state IS DISTINCT FROM 'draft' OR NOT coalesce(ff_private.ff360_pos_snapshot_amount_valid(NEW.lines,NEW.items_subtotal,NEW.delivery_fee),false) OR NEW.item_count IS DISTINCT FROM jsonb_array_length(NEW.lines) THEN RAISE EXCEPTION 'invalid draft snapshot' USING ERRCODE='22023';END IF;
 IF NEW.channel='local' THEN
  IF NEW.business_date IS DISTINCT FROM public.ff_business_date(now()) OR NEW.delivery_fee IS DISTINCT FROM 0::numeric OR NEW.source_order_id IS NOT NULL OR NEW.source_reservation_id IS NOT NULL OR NEW.source_hash IS NOT NULL THEN RAISE EXCEPTION 'invalid local draft scope' USING ERRCODE='22023';END IF;
  SELECT snapshot_hash INTO STRICT h FROM ff_private.ff360_menu_sync_state WHERE singleton FOR SHARE;
  IF h IS DISTINCT FROM NEW.catalog_hash THEN RAISE EXCEPTION 'catalog revision changed' USING ERRCODE='22023';END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(NEW.lines) x WHERE jsonb_typeof(x->'option_id') IS DISTINCT FROM 'string' OR jsonb_typeof(x->'sku') IS DISTINCT FROM 'string' OR jsonb_typeof(x->'notes') IS DISTINCT FROM 'string' OR length(x->>'notes')>500) THEN RAISE EXCEPTION 'invalid local line identity' USING ERRCODE='22023';END IF;
  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('name',x->>'name','qty',x->'quantity','price',x->'unit_price','ff360_option_id',x->>'option_id','ff360_sku',x->>'sku','item_notes',x->>'notes','ff360_ref',x->>'meal_ref','ff360_addon_id',x->>'addon_id')) ORDER BY n) INTO rows FROM jsonb_array_elements(NEW.lines) WITH ORDINALITY e(x,n);
  IF ff_private.ff360_validate_menu_rows(rows,'priced') IS DISTINCT FROM NEW.item_count THEN RAISE EXCEPTION 'local draft coverage mismatch' USING ERRCODE='22023';END IF;
 ELSIF NEW.channel IN ('delivery','reservation') THEN
  IF NEW.catalog_hash IS NOT NULL OR (NEW.channel='delivery' AND (NEW.source_order_id IS NULL OR NEW.source_reservation_id IS NOT NULL)) OR (NEW.channel='reservation' AND (NEW.source_reservation_id IS NULL OR NEW.source_order_id IS NOT NULL)) THEN RAISE EXCEPTION 'invalid linked draft scope' USING ERRCODE='22023';END IF;
  source:=ff_private.ff360_pos_linked_snapshot_check(NEW.branch_id,NEW.channel,coalesce(NEW.source_order_id,NEW.source_reservation_id));
  IF source IS DISTINCT FROM jsonb_build_object('source_hash',NEW.source_hash,'request_hash',NEW.request_hash,'business_date',NEW.business_date,'item_count',NEW.item_count,'items_subtotal',NEW.items_subtotal,'delivery_fee',NEW.delivery_fee,'lines',NEW.lines) THEN RAISE EXCEPTION 'linked draft differs from source' USING ERRCODE='22023';END IF;
 ELSE RAISE EXCEPTION 'invalid draft channel' USING ERRCODE='22023';END IF;
 IF ff_private.ff360_pos_draft_scope_current(NEW.branch_id) IS DISTINCT FROM true OR NEW.created_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'draft actor or scope mismatch' USING ERRCODE='42501';END IF;
 NEW.created_at:=clock_timestamp();
 RETURN NEW;
END $function$
;
DO $guard$ BEGIN
 IF EXISTS(SELECT FROM pg_temp.ff360_draft_scope_before b LEFT JOIN pg_proc p USING(oid) WHERE p.oid IS NULL OR ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS DISTINCT FROM ROW(b.proacl,b.proowner,b.provolatile,b.prosecdef,b.proconfig)) THEN RAISE EXCEPTION 'draft attributes changed';END IF;
END $guard$;
COMMIT;
