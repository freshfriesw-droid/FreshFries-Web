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
DO $guard$ BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_financial_dev_status(uuid)'::regprocedure))<>'954001b3fc64ab27d1e63f577082b744' OR md5(pg_get_functiondef('ff_private.ff360_cashbox_opening_draft_insert_guard()'::regprocedure))<>'dacaaf6e622d07c99baca27025099206' THEN RAISE EXCEPTION 'assignment scope baseline changed';END IF;
 CREATE TEMP TABLE ff360_assignment_scope_before ON COMMIT DROP AS SELECT oid,proacl,proowner,provolatile,prosecdef,proconfig FROM pg_proc WHERE oid IN ('ff_private.ff360_financial_dev_status(uuid)'::regprocedure,'ff_private.ff360_cashbox_opening_draft_insert_guard()'::regprocedure);
END $guard$;
CREATE OR REPLACE FUNCTION ff_private.ff360_financial_dev_status(p_branch uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE result jsonb; gate_state boolean;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RETURN NULL;END IF;
 SELECT enabled INTO gate_state FROM ff_private.ff360_financial_dev_gate WHERE singleton;
 IF gate_state IS NULL THEN RETURN NULL;END IF;
 WITH scoped AS MATERIALIZED (SELECT id FROM public.ff_branches WHERE ff_private.ff360_is_operating_branch(id) AND (p_branch IS NULL OR id=p_branch)),
 desks AS MATERIALIZED (
 SELECT d.code,EXISTS(SELECT 1 FROM public.ff_luxe_cashier_staff_desks a JOIN public.ff_profiles p ON p.user_id=a.user_id JOIN public.ff_user_branches ub ON ub.user_id=a.user_id AND ub.branch_id=d.branch_id WHERE a.desk_code=d.code AND p.active AND p.role='cashier') assigned
 FROM public.ff_luxe_cashier_desks d JOIN scoped b ON b.id=d.branch_id WHERE d.active
 ), drafts AS MATERIALIZED (SELECT d.channel FROM ff_private.ff360_pos_drafts d JOIN scoped b ON b.id=d.branch_id),
 shifts AS MATERIALIZED (SELECT s.state FROM ff_private.ff360_cashbox_shifts s JOIN scoped b ON b.id=s.branch_id)
 SELECT jsonb_build_object('schema_version',1,'mode','development_only','scope','operating_branches_only','branch_id',p_branch,'as_of',statement_timestamp(),
 'gate_enabled',gate_state,'commercial_activation',false,
 'desks',(SELECT count(*) FROM desks),'assigned_desks',(SELECT count(*) FROM desks WHERE assigned),
 'drafts',(SELECT count(*) FROM drafts),'local_drafts',(SELECT count(*) FROM drafts WHERE channel='local'),'delivery_drafts',(SELECT count(*) FROM drafts WHERE channel='delivery'),'reservation_drafts',(SELECT count(*) FROM drafts WHERE channel='reservation'),
 'opening_proposals',(SELECT count(*) FROM ff_private.ff360_cashbox_opening_drafts x JOIN scoped b ON b.id=x.branch_id),
 'shifts',(SELECT count(*) FROM shifts),'open_shifts',(SELECT count(*) FROM shifts WHERE state='open'),'closed_shifts',(SELECT count(*) FROM shifts WHERE state='closed'),
 'invoices',(SELECT count(*) FROM ff_private.ff360_pos_invoices x JOIN scoped b ON b.id=x.branch_id),
 'collections',(SELECT count(*) FROM ff_private.ff360_pos_collections x JOIN scoped b ON b.id=x.branch_id),
 'refunds',(SELECT count(*) FROM ff_private.ff360_pos_refunds x JOIN scoped b ON b.id=x.branch_id),
 'closings',(SELECT count(*) FROM ff_private.ff360_cashbox_closings x JOIN scoped b ON b.id=x.branch_id),'voucher_receipts',(SELECT count(*) FROM ff_private.ff360_cashbox_vouchers x JOIN scoped b ON b.id=x.branch_id WHERE direction='in'),'voucher_disbursements',(SELECT count(*) FROM ff_private.ff360_cashbox_vouchers x JOIN scoped b ON b.id=x.branch_id WHERE direction='out'),'voucher_posted',(SELECT count(*) FROM ff_private.ff360_voucher_posting_review x JOIN scoped b ON b.id=x.branch_id WHERE posting_status='posted_development'),'voucher_unposted',(SELECT count(*) FROM ff_private.ff360_voucher_posting_review x JOIN scoped b ON b.id=x.branch_id WHERE posting_status='unposted'),'voucher_reversed',(SELECT count(*) FROM ff_private.ff360_voucher_posting_review x JOIN scoped b ON b.id=x.branch_id WHERE posting_status='reversed_accounting_review_cash_unchanged'))
 INTO result;
 -- Counts only, through the existing scoped manager contract; no source amounts or identifiers exposed.
 RETURN result || jsonb_build_object('pos_journal_review',(
 SELECT jsonb_build_object('source','ff360_pos_journal_review','mode','development_reconciliation_only','events',count(*),
 'unposted',count(*) FILTER(WHERE posting_status='unposted'),
 'posted',count(*) FILTER(WHERE posting_status='posted_development'),
 'reversed',count(*) FILTER(WHERE posting_status='reversed_accounting_review_source_unchanged'),
 'review_required',count(*) FILTER(WHERE posting_status='review_required'))
 FROM ff_private.ff360_pos_journal_review v
 WHERE ff_private.ff360_is_operating_branch(v.branch_id) AND (p_branch IS NULL OR v.branch_id=p_branch)));
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_cashbox_opening_draft_insert_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
 IF NEW.branch_id IS NULL OR NOT ff_private.ff360_manager_context(NEW.branch_id) OR NEW.requested_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'cashbox opening manager required' USING ERRCODE='42501';END IF;
 IF NEW.business_date IS NULL OR NEW.business_date NOT BETWEEN date '2020-01-01' AND public.ff_business_date(now()) OR NOT ff_private.ff360_cashbox_finite_money(NEW.proposed_opening_cash) OR NEW.proposed_opening_cash NOT BETWEEN 0 AND 100000000000 OR coalesce(length(btrim(NEW.shift_reference)),0) NOT BETWEEN 1 AND 80 OR coalesce(length(btrim(NEW.evidence_reference)),0) NOT BETWEEN 1 AND 300 OR NEW.shift_reference IS DISTINCT FROM btrim(NEW.shift_reference) OR NEW.evidence_reference IS DISTINCT FROM btrim(NEW.evidence_reference) THEN RAISE EXCEPTION 'invalid explicit opening evidence' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id JOIN public.ff_user_branches ub ON ub.user_id=a.user_id AND ub.branch_id=d.branch_id WHERE d.code=NEW.desk_code AND d.branch_id=NEW.branch_id AND d.active AND p.user_id=NEW.cashier_id AND p.role='cashier' AND p.active) THEN RAISE EXCEPTION 'cashier desk assignment not verified' USING ERRCODE='42501';END IF;
 NEW.created_at:=clock_timestamp();RETURN NEW;
END $function$
;
DO $guard$ BEGIN
 IF EXISTS(SELECT FROM pg_temp.ff360_assignment_scope_before b LEFT JOIN pg_proc p USING(oid) WHERE p.oid IS NULL OR ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS DISTINCT FROM ROW(b.proacl,b.proowner,b.provolatile,b.prosecdef,b.proconfig)) THEN RAISE EXCEPTION 'assignment attributes changed';END IF;
END $guard$;
COMMIT;
