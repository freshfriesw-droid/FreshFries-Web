-- F7 / Decision 46: unified POS draft, linked to existing LUXE source without repricing.
-- Not an invoice, no cash posting or change to existing order state. Private only.
BEGIN;
ALTER TABLE ff_private.ff360_pos_drafts
 DROP CONSTRAINT ff360_pos_drafts_channel_check,
 ALTER COLUMN catalog_hash DROP NOT NULL,
 ADD COLUMN source_order_id uuid UNIQUE REFERENCES public.ff_orders(id),
 ADD COLUMN source_reservation_id uuid UNIQUE REFERENCES public.ff49_reservations(id),
 ADD COLUMN source_hash text CHECK (source_hash ~ '^[0-9a-f]{64}$'),
 ADD COLUMN delivery_fee numeric(18,2) NOT NULL DEFAULT 0 CHECK (delivery_fee>=0),
 ADD CONSTRAINT ff360_pos_draft_source_check CHECK (
 (channel='local' AND catalog_hash IS NOT NULL AND source_order_id IS NULL AND source_reservation_id IS NULL AND source_hash IS NULL AND delivery_fee=0)
 OR (channel='delivery' AND catalog_hash IS NULL AND source_order_id IS NOT NULL AND source_reservation_id IS NULL AND source_hash IS NOT NULL)
 OR (channel='reservation' AND catalog_hash IS NULL AND source_order_id IS NULL AND source_reservation_id IS NOT NULL AND source_hash IS NOT NULL AND delivery_fee=0)
 );
CREATE FUNCTION ff_private.ff360_pos_create_linked_draft(p_request uuid,p_branch uuid,p_channel text,p_source uuid)
RETURNS jsonb LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE actor uuid:=auth.uid(); o public.ff_orders%ROWTYPE; r public.ff49_reservations%ROWTYPE; saved ff_private.ff360_pos_drafts%ROWTYPE; prior ff_private.ff360_pos_drafts%ROWTYPE; lines jsonb; source_digest text; request_digest text; subtotal numeric; fee numeric:=0; source_day date; item_count int; source_state text; invalid_count bigint;
BEGIN
 IF p_branch IS NULL OR NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 IF p_request IS NULL OR p_source IS NULL OR p_channel IS NULL OR p_channel NOT IN ('delivery','reservation') THEN RAISE EXCEPTION 'invalid source request' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-pos-draft:'||p_request::text,0));
 -- Source row lock coordinates with existing order/receipt mutations. Never price from the current menu.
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
 SELECT * INTO prior FROM ff_private.ff360_pos_drafts WHERE request_id=p_request;
 IF FOUND THEN
  IF prior.created_by IS DISTINCT FROM actor OR prior.request_hash IS DISTINCT FROM request_digest OR prior.source_hash IS DISTINCT FROM source_digest THEN RAISE EXCEPTION 'linked draft request conflict or source changed' USING ERRCODE='23505';END IF;
  saved:=prior;
 ELSE
  INSERT INTO ff_private.ff360_pos_drafts(request_id,branch_id,created_by,business_date,channel,request_hash,item_count,items_subtotal,lines,source_order_id,source_reservation_id,source_hash,delivery_fee)
  VALUES(p_request,p_branch,actor,source_day,p_channel,request_digest,item_count,subtotal,lines,CASE WHEN p_channel='delivery' THEN p_source END,CASE WHEN p_channel='reservation' THEN p_source END,source_digest,fee) RETURNING * INTO saved;
 END IF;
 RETURN jsonb_build_object('id',saved.id,'state',saved.state,'branch_id',saved.branch_id,'channel',saved.channel,'source_id',p_source,'business_date',saved.business_date,'items_subtotal',saved.items_subtotal,'delivery_fee',saved.delivery_fee,'total',saved.items_subtotal+saved.delivery_fee,'source_hash',saved.source_hash,'item_count',saved.item_count,'lines',saved.lines,'reused',prior.id IS NOT NULL,'financial_posting',false);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_pos_create_linked_draft(uuid,uuid,text,uuid) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid; ms uuid; cs uuid; css uuid; b uuid;b2 uuid; o uuid; r uuid; req uuid:=gen_random_uuid(); req2 uuid:=gen_random_uuid(); v jsonb; again jsonb; n bigint; pcount bigint; rcount bigint; pushcount bigint; ordnum bigint;
BEGIN
 SELECT count(*) INTO n FROM ff_private.ff360_pos_drafts;SELECT count(*) INTO pcount FROM public.ff_orders;SELECT count(*) INTO rcount FROM public.ff49_reservations;SELECT count(*) INTO pushcount FROM public.ff_push_jobs;
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT p.user_id,s.id INTO cs,css FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='customer_service' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active;
 SELECT id INTO STRICT b2 FROM public.ff_branches WHERE code='sam_mall' AND active;
 IF m IS NULL OR cs IS NULL THEN RAISE EXCEPTION 'session fixture unavailable';END IF;
 BEGIN
  PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
  -- Reservation fixture is not sent externally; order fixture initially delivered avoids push insertion, then set new. Noon avoids closed-hours warning.
  SELECT coalesce(max(order_number),990000)+1000000 INTO ordnum FROM public.ff_orders WHERE branch_id=b;
  INSERT INTO public.ff_orders(branch_id,order_number,phone_snapshot,items_total,delivery_fee,total,status,order_type,created_by,created_at) VALUES(b,ordnum,'QA-only',1234,300,1534,'delivered','delivery',m,((now() at time zone 'Asia/Aden')::date+time '12:00') at time zone 'Asia/Aden') RETURNING id INTO o;
  UPDATE public.ff_orders SET status='new' WHERE id=o;
  INSERT INTO public.ff_order_items(order_id,item_name,quantity,unit_price,line_total) VALUES(o,'QA historical item',2,617,1234);
  INSERT INTO public.ff49_reservations(branch_id,customer_name,customer_phone,pickup_at,items,created_by,status) VALUES(b,'QA only','00000',now()+interval '1 hour','[{"name":"QA historical reservation","qty":2,"price":777}]',m,'confirmed') RETURNING id INTO r;
  v:=ff_private.ff360_pos_create_linked_draft(req,b,'delivery',o);again:=ff_private.ff360_pos_create_linked_draft(req,b,'delivery',o);
  IF (v->>'total')::numeric<>1534 OR (v->>'items_subtotal')::numeric<>1234 OR v->>'id' IS DISTINCT FROM again->>'id' OR again->>'reused' IS DISTINCT FROM 'true' OR v->>'financial_posting' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'delivery snapshot failed';END IF;
  v:=ff_private.ff360_pos_create_linked_draft(req2,b,'reservation',r);
  IF (v->>'total')::numeric<>1554 OR (v->>'delivery_fee')::numeric<>0 OR v->>'financial_posting' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'reservation snapshot failed';END IF;
  BEGIN PERFORM ff_private.ff360_pos_create_linked_draft(gen_random_uuid(),b,'delivery',o);RAISE EXCEPTION 'duplicate source accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
  BEGIN PERFORM ff_private.ff360_pos_create_linked_draft(gen_random_uuid(),b,'reservation',r);RAISE EXCEPTION 'duplicate reservation accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
  BEGIN PERFORM ff_private.ff360_pos_create_linked_draft(gen_random_uuid(),b2,'delivery',o);RAISE EXCEPTION 'wrong branch accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
  BEGIN UPDATE public.ff49_reservations SET revision=revision+1 WHERE id=r; PERFORM ff_private.ff360_pos_create_linked_draft(req2,b,'reservation',r);RAISE EXCEPTION 'changed reservation accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
  BEGIN INSERT INTO public.ff49_cashier_receipts(order_id,received_by,invoiced_by,invoiced_at) VALUES(o,m,m,now()); PERFORM ff_private.ff360_pos_create_linked_draft(req,b,'delivery',o);RAISE EXCEPTION 'already invoiced source accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
  BEGIN UPDATE public.ff_orders SET total=999 WHERE id=o;PERFORM ff_private.ff360_pos_create_linked_draft(req,b,'delivery',o);RAISE EXCEPTION 'mismatched total accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
  PERFORM set_config('request.jwt.claim.sub',cs::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',cs,'session_id',css,'role','authenticated')::text,true);
  BEGIN PERFORM ff_private.ff360_pos_create_linked_draft(gen_random_uuid(),b,'reservation',r);RAISE EXCEPTION 'nonmanager accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
  IF (SELECT count(*) FROM public.ff_push_jobs)<>pushcount THEN RAISE EXCEPTION 'unexpected fixture notification';END IF;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback source fixtures';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF (SELECT count(*) FROM ff_private.ff360_pos_drafts)<>n OR (SELECT count(*) FROM public.ff_orders)<>pcount OR (SELECT count(*) FROM public.ff49_reservations)<>rcount OR (SELECT count(*) FROM public.ff_push_jobs)<>pushcount THEN RAISE EXCEPTION 'fixture residue';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) x WHERE has_function_privilege(x,'ff_private.ff360_pos_create_linked_draft(uuid,uuid,text,uuid)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected execute access';END IF;
END $qa$;
COMMIT;