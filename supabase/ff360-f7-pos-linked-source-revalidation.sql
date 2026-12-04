-- F7: one authoritative linked snapshot projection; independently validate source on invoice insert.
DO $pre$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_pos_create_linked_draft(uuid,uuid,text,uuid)'::regprocedure)) IS DISTINCT FROM 'dc16ea2ef2141f86141824d85716b986' OR md5(pg_get_functiondef('ff_private.ff360_pos_linked_snapshot_check(uuid,text,uuid)'::regprocedure)) IS DISTINCT FROM '6a90d6fe5958e1965a14800702b73740' OR md5(pg_get_functiondef('ff_private.ff360_pos_storage_integrity()'::regprocedure)) IS DISTINCT FROM 'c9fd49db84f5305b1592776353bb6f34' THEN RAISE EXCEPTION 'POS source changed; reconcile';END IF;
END $pre$;
CREATE OR REPLACE FUNCTION ff_private.ff360_pos_create_linked_draft(p_request uuid, p_branch uuid, p_channel text, p_source uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE actor uuid:=auth.uid(); source jsonb; saved ff_private.ff360_pos_drafts%ROWTYPE; prior ff_private.ff360_pos_drafts%ROWTYPE; lines jsonb; source_digest text; request_digest text; subtotal numeric; fee numeric:=0; source_day date; item_count int;
BEGIN
 IF p_branch IS NULL OR NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 IF p_request IS NULL OR p_source IS NULL OR p_channel IS NULL OR p_channel NOT IN ('delivery','reservation') THEN RAISE EXCEPTION 'invalid source request' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-pos-draft:'||p_request::text,0));
 -- Source row lock coordinates with existing order/receipt mutations. Never price from the current menu.
 source:=ff_private.ff360_pos_linked_snapshot_check(p_branch,p_channel,p_source);
 source_digest:=source->>'source_hash';request_digest:=source->>'request_hash';source_day:=(source->>'business_date')::date;item_count:=(source->>'item_count')::int;subtotal:=(source->>'items_subtotal')::numeric;fee:=(source->>'delivery_fee')::numeric;lines:=source->'lines';
 SELECT * INTO prior FROM ff_private.ff360_pos_drafts WHERE request_id=p_request;
 IF FOUND THEN
  IF prior.created_by IS DISTINCT FROM actor OR prior.request_hash IS DISTINCT FROM request_digest OR prior.source_hash IS DISTINCT FROM source_digest THEN RAISE EXCEPTION 'linked draft request conflict or source changed' USING ERRCODE='23505';END IF;
  saved:=prior;
 ELSE
  INSERT INTO ff_private.ff360_pos_drafts(request_id,branch_id,created_by,business_date,channel,request_hash,item_count,items_subtotal,lines,source_order_id,source_reservation_id,source_hash,delivery_fee)
  VALUES(p_request,p_branch,actor,source_day,p_channel,request_digest,item_count,subtotal,lines,CASE WHEN p_channel='delivery' THEN p_source END,CASE WHEN p_channel='reservation' THEN p_source END,source_digest,fee) RETURNING * INTO saved;
 END IF;
 RETURN jsonb_build_object('id',saved.id,'state',saved.state,'branch_id',saved.branch_id,'channel',saved.channel,'source_id',p_source,'business_date',saved.business_date,'items_subtotal',saved.items_subtotal,'delivery_fee',saved.delivery_fee,'total',saved.items_subtotal+saved.delivery_fee,'source_hash',saved.source_hash,'item_count',saved.item_count,'lines',saved.lines,'reused',prior.id IS NOT NULL,'financial_posting',false);
END $function$;
CREATE OR REPLACE FUNCTION ff_private.ff360_pos_storage_integrity()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;d ff_private.ff360_pos_drafts%ROWTYPE;i ff_private.ff360_pos_invoices%ROWTYPE;c ff_private.ff360_pos_collections%ROWTYPE;paid numeric;refunded numeric;available numeric;h text;source jsonb;rows jsonb;
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id);
 -- Keep existing shift -> invoice -> collection/draft lock order; preserve immutable histories.
 IF TG_TABLE_NAME='ff360_pos_invoices' THEN
  IF NEW.issued_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'invoice actor mismatch' USING ERRCODE='42501';END IF;
 ELSIF TG_TABLE_NAME='ff360_pos_collections' THEN
  IF NEW.collected_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'collection actor mismatch' USING ERRCODE='42501';END IF;
 ELSIF TG_TABLE_NAME='ff360_pos_refunds' THEN
  IF NEW.approved_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'refund actor mismatch' USING ERRCODE='42501';END IF;
 ELSE RAISE EXCEPTION 'unexpected financial storage target' USING ERRCODE='42501';END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=NEW.shift_id AND branch_id=NEW.branch_id AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(now()) THEN RAISE EXCEPTION 'current open shift required' USING ERRCODE='55000';END IF;
 IF TG_TABLE_NAME='ff360_pos_invoices' THEN
  SELECT * INTO d FROM ff_private.ff360_pos_drafts WHERE id=NEW.draft_id AND branch_id=NEW.branch_id FOR UPDATE;
  IF NOT FOUND OR ROW(d.channel,d.items_subtotal,d.delivery_fee,d.lines) IS DISTINCT FROM ROW(NEW.channel,NEW.items_subtotal,NEW.delivery_fee,NEW.lines) OR NEW.business_date IS DISTINCT FROM s.business_date OR NEW.technical_number IS DISTINCT FROM 'DEV-'||NEW.id::text OR NOT ff_private.ff360_pos_snapshot_amount_valid(NEW.lines,NEW.items_subtotal,NEW.delivery_fee) THEN RAISE EXCEPTION 'invoice differs from scoped source snapshot' USING ERRCODE='22023';END IF;
  IF d.channel='local' THEN
   SELECT snapshot_hash INTO STRICT h FROM ff_private.ff360_menu_sync_state WHERE singleton FOR SHARE;
   IF h IS DISTINCT FROM d.catalog_hash THEN RAISE EXCEPTION 'catalog revision changed' USING ERRCODE='22023';END IF;
   SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('name',x->>'name','qty',x->'quantity','price',x->'unit_price','ff360_option_id',x->>'option_id','ff360_sku',x->>'sku','item_notes',x->>'notes','ff360_ref',x->>'meal_ref','ff360_addon_id',x->>'addon_id')) ORDER BY n) INTO rows FROM jsonb_array_elements(d.lines) WITH ORDINALITY e(x,n);
   IF ff_private.ff360_validate_menu_rows(rows,'priced') IS DISTINCT FROM d.item_count THEN RAISE EXCEPTION 'local draft changed' USING ERRCODE='22023';END IF;
  ELSIF d.channel IN ('delivery','reservation') THEN
   source:=ff_private.ff360_pos_linked_snapshot_check(d.branch_id,d.channel,coalesce(d.source_order_id,d.source_reservation_id));
   IF source IS DISTINCT FROM jsonb_build_object('source_hash',d.source_hash,'request_hash',d.request_hash,'business_date',d.business_date,'item_count',d.item_count,'items_subtotal',d.items_subtotal,'delivery_fee',d.delivery_fee,'lines',d.lines) THEN RAISE EXCEPTION 'linked invoice source changed' USING ERRCODE='22023';END IF;
  ELSE RAISE EXCEPTION 'invalid invoice channel' USING ERRCODE='22023';END IF;
  RETURN NEW;
 END IF;
 IF NEW.amount IS NULL OR NEW.amount::text IN ('NaN','Infinity','-Infinity') OR NEW.amount<=0 OR NEW.method NOT IN ('cash','wallet','bank') OR (NEW.method='cash' AND NEW.external_ref IS NOT NULL) OR (NEW.method<>'cash' AND (coalesce(length(btrim(NEW.external_ref)),0) NOT BETWEEN 1 AND 160 OR NEW.external_ref IS DISTINCT FROM btrim(NEW.external_ref))) THEN RAISE EXCEPTION 'invalid financial amount or reference' USING ERRCODE='22023';END IF;
 SELECT * INTO i FROM ff_private.ff360_pos_invoices WHERE id=NEW.invoice_id AND branch_id=NEW.branch_id FOR UPDATE;
 IF NOT FOUND OR i.total IS NULL OR i.total::text IN ('NaN','Infinity','-Infinity') THEN RAISE EXCEPTION 'scoped invoice unavailable' USING ERRCODE='42501';END IF;
 IF TG_TABLE_NAME='ff360_pos_collections' THEN
  SELECT coalesce(sum(amount),0) INTO paid FROM ff_private.ff360_pos_collections WHERE invoice_id=i.id;
  IF paid::text IN ('NaN','Infinity','-Infinity') OR paid+NEW.amount>i.total THEN RAISE EXCEPTION 'collection exceeds invoice amount' USING ERRCODE='22023';END IF;
 ELSE
  SELECT * INTO c FROM ff_private.ff360_pos_collections WHERE id=NEW.collection_id AND invoice_id=i.id AND branch_id=i.branch_id FOR UPDATE;
  IF NOT FOUND OR c.method IS DISTINCT FROM NEW.method OR c.amount::text IN ('NaN','Infinity','-Infinity') OR (NEW.external_ref IS NOT NULL AND NEW.external_ref=c.external_ref) OR coalesce(length(btrim(NEW.reason)),0) NOT BETWEEN 5 AND 500 OR coalesce(length(btrim(NEW.approval_ref)),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'refund original collection or approval invalid' USING ERRCODE='22023';END IF;
  SELECT coalesce(sum(amount),0) INTO refunded FROM ff_private.ff360_pos_refunds WHERE collection_id=c.id;
  IF refunded::text IN ('NaN','Infinity','-Infinity') OR refunded+NEW.amount>c.amount THEN RAISE EXCEPTION 'refund exceeds original collection' USING ERRCODE='22023';END IF;
  IF c.method='cash' THEN
   available:=ff_private.ff360_cashbox_available_cash(s.id);
   IF available IS NULL OR available::text IN ('NaN','Infinity','-Infinity') OR available<NEW.amount THEN RAISE EXCEPTION 'insufficient development cash in refund shift' USING ERRCODE='22023';END IF;
  END IF;
 END IF;
 RETURN NEW;
END $function$;
DO $qa$
DECLARE u uuid:=gen_random_uuid();v uuid:=gen_random_uuid();
BEGIN
 IF position('ff360_pos_linked_snapshot_check' IN pg_get_functiondef('ff_private.ff360_pos_create_linked_draft(uuid,uuid,text,uuid)'::regprocedure))=0 OR position('FROM public.ff_orders' IN pg_get_functiondef('ff_private.ff360_pos_create_linked_draft(uuid,uuid,text,uuid)'::regprocedure))<>0 THEN RAISE EXCEPTION 'projection not centralized';END IF;
 IF position('ff360_pos_linked_snapshot_check' IN pg_get_functiondef('ff_private.ff360_pos_storage_integrity()'::regprocedure))=0 OR position('ff360_validate_menu_rows' IN pg_get_functiondef('ff_private.ff360_pos_storage_integrity()'::regprocedure))=0 THEN RAISE EXCEPTION 'source insert guard missing';END IF;
 BEGIN PERFORM ff_private.ff360_pos_create_linked_draft(u,v,'reservation',u);RAISE EXCEPTION 'unbound draft allowed';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_pos_issue_dev_invoice(u,v,u,u);RAISE EXCEPTION 'unbound invoice allowed';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 IF EXISTS(SELECT 1 FROM pg_roles r CROSS JOIN pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE r.rolname IN ('anon','authenticated','service_role') AND n.nspname='ff_private' AND p.proname IN ('ff360_pos_create_linked_draft','ff360_pos_linked_snapshot_check','ff360_pos_storage_integrity') AND has_function_privilege(r.rolname,p.oid,'EXECUTE')) THEN RAISE EXCEPTION 'unexpected client ACL';END IF;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_pos_drafts) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'unexpected development state';END IF;
END $qa$;
