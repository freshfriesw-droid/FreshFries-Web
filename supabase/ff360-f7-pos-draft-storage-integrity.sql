-- F7: protect draft snapshots at storage. No new client ACL or transaction activation.
DO $pre$
BEGIN
 LOCK TABLE ff_private.ff360_pos_drafts IN SHARE ROW EXCLUSIVE MODE;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_pos_drafts) THEN RAISE EXCEPTION 'Existing drafts require compatibility review';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_pos_create_linked_draft(uuid,uuid,text,uuid)'::regprocedure)) IS DISTINCT FROM 'dc16ea2ef2141f86141824d85716b986'
 OR md5(pg_get_functiondef('ff_private.ff360_pos_create_local_draft(uuid,uuid,jsonb)'::regprocedure)) IS DISTINCT FROM '3b4b1a1709152f250449b1d5319cb004'
 OR md5(pg_get_functiondef('ff_private.ff360_pos_snapshot_amount_valid(jsonb,numeric,numeric)'::regprocedure)) IS DISTINCT FROM '77845a97170f1f162ce9ea48e9915dab'
 OR md5(pg_get_functiondef('ff_private.ff360_financial_immutable()'::regprocedure)) IS DISTINCT FROM '9963aaa26aa336bce0d8dcb7deda7443'
 THEN RAISE EXCEPTION 'Draft dependencies changed';END IF;
END $pre$;
CREATE FUNCTION ff_private.ff360_pos_linked_snapshot_check(p_branch uuid,p_channel text,p_source uuid)
RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE o public.ff_orders%ROWTYPE;r public.ff49_reservations%ROWTYPE;lines jsonb;source_digest text;request_digest text;subtotal numeric;fee numeric:=0;source_day date;item_count int;source_state text;invalid_count bigint;
BEGIN
 IF p_branch IS NULL OR NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 IF p_source IS NULL OR p_channel IS NULL OR p_channel NOT IN ('delivery','reservation') THEN RAISE EXCEPTION 'invalid source request' USING ERRCODE='22023';END IF;
 IF p_channel='delivery' THEN
  SELECT * INTO o FROM public.ff_orders WHERE id=p_source AND branch_id=p_branch FOR UPDATE;
  IF NOT FOUND OR o.order_type<>'delivery' THEN RAISE EXCEPTION 'source unavailable in branch' USING ERRCODE='42501';END IF;
  IF o.status IN ('cancelled','canceled','delivered','reservation_completed') OR o.payment_status IS DISTINCT FROM 'unpaid' OR EXISTS(SELECT 1 FROM ff_private.ff360_invoice_reference_events e WHERE e.order_id=o.id) OR EXISTS(SELECT 1 FROM public.ff38_order_additions a WHERE a.order_id=o.id AND a.status<>'cancelled') OR EXISTS(SELECT 1 FROM public.ff50_order_changes c WHERE c.order_id=o.id AND c.status IN ('requested','approved','service_confirmed')) THEN RAISE EXCEPTION 'order already settled, referenced, or requires reconciliation' USING ERRCODE='22023';END IF;
  SELECT jsonb_agg(jsonb_build_object('source_line_id',i.id,'name',i.item_name,'quantity',i.quantity,'unit_price',i.unit_price,'line_total',i.line_total,'notes',i.item_notes,'offer_name',i.a10_offer_name) ORDER BY i.id),sum(i.line_total),count(*)::int,count(*) FILTER(WHERE i.quantity<=0 OR i.quantity<>trunc(i.quantity) OR i.quantity>100 OR i.unit_price<0 OR i.unit_price<>round(i.unit_price,2) OR i.line_total<>i.quantity*i.unit_price OR length(btrim(i.item_name))=0 OR i.unit_price::text IN ('NaN','Infinity','-Infinity') OR i.quantity::text IN ('NaN','Infinity','-Infinity'))
  INTO lines,subtotal,item_count,invalid_count FROM public.ff_order_items i WHERE i.order_id=o.id;
  fee:=o.delivery_fee;source_day:=o.business_date;source_state:=o.status;
  IF invalid_count<>0 OR subtotal IS DISTINCT FROM o.items_total OR fee<0 OR fee<>round(fee,2) OR fee::text IN ('NaN','Infinity','-Infinity') OR o.total IS DISTINCT FROM subtotal+fee THEN RAISE EXCEPTION 'order totals require reconciliation' USING ERRCODE='22023';END IF;
 ELSE
  SELECT * INTO r FROM public.ff49_reservations WHERE id=p_source AND branch_id=p_branch FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'source unavailable in branch' USING ERRCODE='42501';END IF;
  IF r.status NOT IN ('confirmed','preparing','ready') THEN RAISE EXCEPTION 'reservation not eligible for draft' USING ERRCODE='22023';END IF;
  IF jsonb_typeof(r.items) IS DISTINCT FROM 'array' OR jsonb_array_length(r.items) NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'invalid reservation lines' USING ERRCODE='22023';END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(r.items) x WHERE jsonb_typeof(x) IS DISTINCT FROM 'object' OR jsonb_typeof(x->'name') IS DISTINCT FROM 'string' OR length(btrim(x->>'name'))=0 OR jsonb_typeof(x->'qty') IS DISTINCT FROM 'number' OR jsonb_typeof(x->'price') IS DISTINCT FROM 'number') THEN RAISE EXCEPTION 'invalid reservation line fields' USING ERRCODE='22023';END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(r.items) x WHERE (x->>'qty')::numeric NOT BETWEEN 1 AND 100 OR (x->>'qty')::numeric<>trunc((x->>'qty')::numeric) OR (x->>'price')::numeric NOT BETWEEN 0 AND 100000000000 OR (x->>'price')::numeric<>round((x->>'price')::numeric,2)) THEN RAISE EXCEPTION 'invalid reservation amounts' USING ERRCODE='22023';END IF;
  SELECT jsonb_agg(jsonb_build_object('source_line_index',n,'option_id',x->>'ff360_option_id','sku',x->>'ff360_sku','name',x->>'name','quantity',(x->>'qty')::numeric,'unit_price',(x->>'price')::numeric,'line_total',(x->>'qty')::numeric*(x->>'price')::numeric,'notes',coalesce(x->>'item_notes','')) ORDER BY n),sum((x->>'qty')::numeric*(x->>'price')::numeric),count(*)::int INTO lines,subtotal,item_count FROM jsonb_array_elements(r.items) WITH ORDINALITY e(x,n);
  source_day:=public.ff_business_date(r.pickup_at);source_state:=r.status;
 END IF;
 IF item_count NOT BETWEEN 1 AND 100 OR subtotal IS NULL OR subtotal<0 OR octet_length(lines::text)>250000 THEN RAISE EXCEPTION 'invalid source snapshot' USING ERRCODE='22023';END IF;
 source_digest:=encode(extensions.digest(jsonb_build_object('channel',p_channel,'source',p_source,'branch',p_branch,'state',source_state,'source_day',source_day,'subtotal',subtotal,'fee',fee,'lines',lines,'reservation_revision',r.revision)::text,'sha256'),'hex');
 request_digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'channel',p_channel,'source',p_source,'source_hash',source_digest)::text,'sha256'),'hex');

 RETURN jsonb_build_object('source_hash',source_digest,'request_hash',request_digest,'business_date',source_day,'item_count',item_count,'items_subtotal',subtotal,'delivery_fee',fee,'lines',lines);
END $fn$;
CREATE FUNCTION ff_private.ff360_pos_draft_insert_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE h text;rows jsonb;source jsonb;
BEGIN
 IF NEW.branch_id IS NULL OR NOT ff_private.ff360_manager_context(NEW.branch_id) OR NEW.created_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'draft actor or scope mismatch' USING ERRCODE='42501';END IF;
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
 NEW.created_at:=clock_timestamp();
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_pos_linked_snapshot_check(uuid,text,uuid),ff_private.ff360_pos_draft_insert_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_pos_draft_insert_guard BEFORE INSERT ON ff_private.ff360_pos_drafts FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_pos_draft_insert_guard();
CREATE TRIGGER ff360_pos_draft_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_pos_drafts FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
DO $qa$
DECLARE u uuid:=gen_random_uuid();v uuid:=gen_random_uuid();l jsonb:='[{"name":"QA fixture","quantity":2,"unit_price":12,"line_total":24}]';c int;
BEGIN
 IF NOT ff_private.ff360_pos_snapshot_amount_valid(l,24,0) OR ff_private.ff360_pos_snapshot_amount_valid(l,23,0) OR ff_private.ff360_pos_snapshot_amount_valid(l,'NaN'::numeric,0) OR ff_private.ff360_pos_snapshot_amount_valid(l,24,'Infinity'::numeric) OR ff_private.ff360_pos_snapshot_amount_valid(jsonb_set(l,'{0,line_total}','23'),24,0) THEN RAISE EXCEPTION 'amount predicate regression';END IF;
 BEGIN PERFORM ff_private.ff360_pos_linked_snapshot_check(u,'delivery',v);RAISE EXCEPTION 'unbound source read accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_pos_create_local_draft(u,v,'[]'::jsonb);RAISE EXCEPTION 'unbound local command accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_pos_create_linked_draft(u,v,'reservation',u);RAISE EXCEPTION 'unbound linked command accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 BEGIN INSERT INTO ff_private.ff360_pos_drafts(request_id,branch_id,created_by,business_date,channel,catalog_hash,request_hash,item_count,items_subtotal,lines) VALUES(u,v,u,current_date,'local',repeat('a',64),repeat('b',64),1,24,l);RAISE EXCEPTION 'unbound draft insert accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 SELECT count(*) INTO c FROM pg_trigger WHERE tgrelid='ff_private.ff360_pos_drafts'::regclass AND NOT tgisinternal AND tgenabled='O' AND tgname IN ('ff360_pos_draft_insert_guard','ff360_pos_draft_immutable');
 IF c<>2 THEN RAISE EXCEPTION 'missing draft triggers';END IF;
 IF EXISTS(SELECT 1 FROM pg_roles r CROSS JOIN pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE r.rolname IN ('anon','authenticated','service_role') AND n.nspname='ff_private' AND p.proname IN ('ff360_pos_linked_snapshot_check','ff360_pos_draft_insert_guard') AND has_function_privilege(r.rolname,p.oid,'EXECUTE')) THEN RAISE EXCEPTION 'new client grant';END IF;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_pos_drafts) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'unexpected data or gate state';END IF;
END $qa$;
