-- Require cash on hand before a development cash refund; verify cross-channel issuance and external reference deduplication.
BEGIN;
CREATE OR REPLACE FUNCTION ff_private.ff360_pos_refund_dev(p_request uuid, p_branch uuid, p_collection uuid, p_shift uuid, p_amount numeric, p_reason text, p_approval text, p_ref text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;c ff_private.ff360_pos_collections%ROWTYPE;r ff_private.ff360_pos_refunds%ROWTYPE; reason_value text:=btrim(p_reason); approval_value text:=btrim(p_approval); ref text:=nullif(btrim(p_ref),''); refunded numeric; invoice_key uuid; available_cash numeric;
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF p_request IS NULL OR p_collection IS NULL OR p_shift IS NULL OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity') OR p_amount<=0 OR p_amount<>round(p_amount,2) OR coalesce(length(reason_value),0) NOT BETWEEN 5 AND 500 OR coalesce(length(approval_value),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'refund amount, reason and approval required' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-refund:'||p_request::text,0));
 SELECT * INTO r FROM ff_private.ff360_pos_refunds WHERE request_id=p_request;
 IF FOUND THEN
  IF ROW(r.branch_id,r.collection_id,r.shift_id,r.amount,r.reason,r.approval_ref,r.external_ref,r.approved_by) IS DISTINCT FROM ROW(p_branch,p_collection,p_shift,p_amount,reason_value,approval_value,ref,auth.uid()) THEN RAISE EXCEPTION 'refund request conflict' USING ERRCODE='23505';END IF;
  RETURN r.id;
 END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=p_shift AND branch_id=p_branch AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(now()) THEN RAISE EXCEPTION 'open shift required' USING ERRCODE='55000';END IF;
 SELECT invoice_id INTO invoice_key FROM ff_private.ff360_pos_collections WHERE id=p_collection AND branch_id=p_branch;
 IF NOT FOUND THEN RAISE EXCEPTION 'original collection unavailable' USING ERRCODE='42501';END IF;
 PERFORM 1 FROM ff_private.ff360_pos_invoices WHERE id=invoice_key AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'invoice unavailable' USING ERRCODE='42501';END IF;
 SELECT * INTO c FROM ff_private.ff360_pos_collections WHERE id=p_collection AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'original collection unavailable' USING ERRCODE='42501';END IF;
 IF (c.method='cash' AND ref IS NOT NULL) OR (c.method<>'cash' AND coalesce(length(ref),0) NOT BETWEEN 1 AND 160) OR (ref IS NOT NULL AND ref=c.external_ref) THEN RAISE EXCEPTION 'refund transfer evidence required and must identify the refund' USING ERRCODE='22023';END IF;
 SELECT coalesce(sum(amount),0) INTO refunded FROM ff_private.ff360_pos_refunds WHERE collection_id=c.id;
 IF refunded+p_amount>c.amount THEN RAISE EXCEPTION 'refund exceeds original collection' USING ERRCODE='22023';END IF;
 IF c.method='cash' THEN
  SELECT s.opening_cash+coalesce((SELECT sum(x.amount) FROM ff_private.ff360_pos_collections x WHERE x.shift_id=s.id AND x.method='cash'),0)-coalesce((SELECT sum(y.amount) FROM ff_private.ff360_pos_refunds y WHERE y.shift_id=s.id AND y.method='cash'),0) INTO available_cash;
  IF available_cash<p_amount THEN RAISE EXCEPTION 'insufficient development cash in refund shift' USING ERRCODE='22023';END IF;
 END IF;
 INSERT INTO ff_private.ff360_pos_refunds(request_id,collection_id,invoice_id,shift_id,branch_id,approved_by,amount,method,external_ref,reason,approval_ref)
 VALUES(p_request,c.id,c.invoice_id,s.id,p_branch,auth.uid(),p_amount,c.method,ref,reason_value,approval_value) RETURNING * INTO r;
 RETURN r.id;
END $function$
;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;ca uuid;desk text;opening uuid;shift uuid;newshift uuid;draft uuid;inv uuid;delivery uuid;res uuid;delivery_req uuid:=gen_random_uuid();res_req uuid:=gen_random_uuid();cash_payment uuid;wallet_payment uuid;wallet_ref text:='QA-EXT-'||gen_random_uuid()::text;v jsonb;dt date:=public.ff_business_date(now());n bigint;rn bigint;pn bigint;ordnum bigint;
BEGIN
 SELECT count(*) INTO n FROM public.ff_orders;SELECT count(*) INTO rn FROM public.ff49_reservations;SELECT count(*) INTO pn FROM public.ff_push_jobs;
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT d.branch_id,d.code,p.user_id INTO b,desk,ca FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE d.active AND p.active AND p.role='cashier' AND ff_private.ff360_is_operating_branch(d.branch_id) ORDER BY d.code LIMIT 1;
 IF m IS NULL OR ca IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_financial_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 v:=ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,dt,'QA-'||gen_random_uuid()::text,0,'QA explicit zero evidence');
 shift:=ff_private.ff360_cashbox_open_dev_shift(b,(v->>'id')::uuid,'QA approval');
 SELECT coalesce(max(order_number),990000)+1000000 INTO ordnum FROM public.ff_orders WHERE branch_id=b;
 INSERT INTO public.ff_orders(branch_id,order_number,phone_snapshot,items_total,delivery_fee,total,status,order_type,created_by,created_at) VALUES(b,ordnum,'QA-only',1234,300,1534,'delivered','delivery',m,((now() at time zone 'Asia/Aden')::date+time '12:00') at time zone 'Asia/Aden') RETURNING id INTO delivery;
 UPDATE public.ff_orders SET status='new' WHERE id=delivery;
 INSERT INTO public.ff_order_items(order_id,item_name,quantity,unit_price,line_total) VALUES(delivery,'QA historical item',2,617,1234);
 INSERT INTO public.ff49_reservations(branch_id,customer_name,customer_phone,pickup_at,items,created_by,status) VALUES(b,'QA only','00000',now()+interval '1 hour','[{"name":"QA historical reservation","qty":2,"price":777}]',m,'confirmed') RETURNING id INTO res;
 v:=ff_private.ff360_pos_create_linked_draft(delivery_req,b,'delivery',delivery);draft:=(v->>'id')::uuid;
 BEGIN UPDATE public.ff_orders SET total=999 WHERE id=delivery;PERFORM ff_private.ff360_pos_issue_dev_invoice(gen_random_uuid(),b,draft,shift);RAISE EXCEPTION 'changed source invoiced';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN INSERT INTO public.ff49_cashier_receipts(order_id,received_by,invoiced_by,invoiced_at) VALUES(delivery,m,m,now());PERFORM ff_private.ff360_pos_issue_dev_invoice(gen_random_uuid(),b,draft,shift);RAISE EXCEPTION 'externally invoiced source accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 inv:=ff_private.ff360_pos_issue_dev_invoice(gen_random_uuid(),b,draft,shift);
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices i WHERE i.id=inv AND i.channel='delivery' AND i.items_subtotal=1234 AND i.delivery_fee=300 AND i.total=1534) THEN RAISE EXCEPTION 'delivery invoice snapshot failed';END IF;
 cash_payment:=ff_private.ff360_pos_collect_dev(gen_random_uuid(),b,inv,shift,'cash',500);
 wallet_payment:=ff_private.ff360_pos_collect_dev(gen_random_uuid(),b,inv,shift,'wallet',100, wallet_ref);
 v:=ff_private.ff360_pos_create_linked_draft(res_req,b,'reservation',res);draft:=(v->>'id')::uuid;
 inv:=ff_private.ff360_pos_issue_dev_invoice(gen_random_uuid(),b,draft,shift);
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices i WHERE i.id=inv AND i.channel='reservation' AND i.total=1554 AND i.delivery_fee=0) THEN RAISE EXCEPTION 'reservation invoice failed';END IF;
 BEGIN PERFORM ff_private.ff360_pos_collect_dev(gen_random_uuid(),b,inv,shift,'wallet',100,wallet_ref);RAISE EXCEPTION 'duplicate external evidence accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 PERFORM ff_private.ff360_cashbox_close_dev(gen_random_uuid(),b,shift,500);
 v:=ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,dt,'QA-'||gen_random_uuid()::text,0,'QA explicit zero evidence');
 newshift:=ff_private.ff360_cashbox_open_dev_shift(b,(v->>'id')::uuid,'QA approval');
 BEGIN PERFORM ff_private.ff360_pos_refund_dev(gen_random_uuid(),b,cash_payment,newshift,100,'QA return','QA approval');RAISE EXCEPTION 'cash refund without funds accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 IF (SELECT count(*) FROM public.ff_push_jobs)<>pn THEN RAISE EXCEPTION 'unexpected push fixture';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback cross-channel QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_shifts) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_collections) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_refunds) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_closings) OR (SELECT count(*) FROM public.ff_orders)<>n OR (SELECT count(*) FROM public.ff49_reservations)<>rn OR (SELECT count(*) FROM public.ff_push_jobs)<>pn THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;