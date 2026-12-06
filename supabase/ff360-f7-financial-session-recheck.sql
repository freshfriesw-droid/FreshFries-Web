-- F7: retain existing financial gate and manager-only scope; revalidate before storage and successful return.
BEGIN;
DO $guard$ BEGIN
 IF to_regprocedure('ff_private.ff360_pos_draft_scope_current(uuid)') IS NULL THEN RAISE EXCEPTION 'PR245 dependency missing';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_cashbox_close_dev(uuid,uuid,uuid,numeric,text)'::regprocedure))<>'06640ba670cb59b67512bee387052c8b' THEN RAISE EXCEPTION 'financial baseline changed: ff360_cashbox_close_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_cashbox_closing_insert_guard()'::regprocedure))<>'fbc94547f8f9ed78ecd32a47c5fce7fe' THEN RAISE EXCEPTION 'financial baseline changed: ff360_cashbox_closing_insert_guard';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_cashbox_open_dev_shift(uuid,uuid,text)'::regprocedure))<>'48f18ffc22674635c3fceb448e86e4e6' THEN RAISE EXCEPTION 'financial baseline changed: ff360_cashbox_open_dev_shift';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_cashbox_record_voucher_dev(uuid,uuid,uuid,text,text,numeric,text,text,text,text)'::regprocedure))<>'25f4f9d7558d364559a0901012cef981' THEN RAISE EXCEPTION 'financial baseline changed: ff360_cashbox_record_voucher_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_cashbox_shift_actor_guard()'::regprocedure))<>'118c86fa3f611941416720e42a6b1944' THEN RAISE EXCEPTION 'financial baseline changed: ff360_cashbox_shift_actor_guard';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_cashbox_voucher_insert_guard()'::regprocedure))<>'c805e0da21f4d86a6165baf0059d5d3e' THEN RAISE EXCEPTION 'financial baseline changed: ff360_cashbox_voucher_insert_guard';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_financial_dev_guard(uuid)'::regprocedure))<>'bd9b7ce0f3c6f59b905311bea9c3896b' THEN RAISE EXCEPTION 'financial baseline changed: ff360_financial_dev_guard';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_pos_collect_dev(uuid,uuid,uuid,uuid,text,numeric,text)'::regprocedure))<>'0ea9ca887cc48d11ab3b4253b0a4b241' THEN RAISE EXCEPTION 'financial baseline changed: ff360_pos_collect_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_pos_issue_dev_invoice(uuid,uuid,uuid,uuid)'::regprocedure))<>'f2c11676a094aaabf0c33712fd2bc912' THEN RAISE EXCEPTION 'financial baseline changed: ff360_pos_issue_dev_invoice';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_pos_refund_dev(uuid,uuid,uuid,uuid,numeric,text,text,text)'::regprocedure))<>'7361757b35a6d850942623ec587d2be1' THEN RAISE EXCEPTION 'financial baseline changed: ff360_pos_refund_dev';END IF;
 IF md5(pg_get_functiondef('ff_private.ff360_pos_storage_integrity()'::regprocedure))<>'5ec3c7029ef0f209dfca4f1cb1f19601' THEN RAISE EXCEPTION 'financial baseline changed: ff360_pos_storage_integrity';END IF;
 CREATE TEMP TABLE ff360_financial_scope_before ON COMMIT DROP AS SELECT oid,proacl,proowner,provolatile,prosecdef,proconfig FROM pg_proc WHERE oid IN ('ff_private.ff360_cashbox_close_dev(uuid,uuid,uuid,numeric,text)'::regprocedure,'ff_private.ff360_cashbox_closing_insert_guard()'::regprocedure,'ff_private.ff360_cashbox_open_dev_shift(uuid,uuid,text)'::regprocedure,'ff_private.ff360_cashbox_record_voucher_dev(uuid,uuid,uuid,text,text,numeric,text,text,text,text)'::regprocedure,'ff_private.ff360_cashbox_shift_actor_guard()'::regprocedure,'ff_private.ff360_cashbox_voucher_insert_guard()'::regprocedure,'ff_private.ff360_financial_dev_guard(uuid)'::regprocedure,'ff_private.ff360_pos_collect_dev(uuid,uuid,uuid,uuid,text,numeric,text)'::regprocedure,'ff_private.ff360_pos_issue_dev_invoice(uuid,uuid,uuid,uuid)'::regprocedure,'ff_private.ff360_pos_refund_dev(uuid,uuid,uuid,uuid,numeric,text,text,text)'::regprocedure,'ff_private.ff360_pos_storage_integrity()'::regprocedure);
END $guard$;
CREATE OR REPLACE FUNCTION ff_private.ff360_cashbox_close_dev(p_request uuid, p_branch uuid, p_shift uuid, p_counted numeric, p_reason text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;c ff_private.ff360_cashbox_closings%ROWTYPE;cash_in numeric;cash_out numeric;voucher_in numeric;voucher_out numeric;wallet_net numeric;bank_net numeric;expected numeric;reason_value text:=nullif(btrim(p_reason),'');
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF p_request IS NULL OR p_shift IS NULL OR p_counted IS NULL OR p_counted::text IN ('NaN','Infinity','-Infinity') OR p_counted<0 OR p_counted<>round(p_counted,2) OR length(coalesce(reason_value,''))>500 THEN RAISE EXCEPTION 'explicit counted cash required' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-closing:'||p_request::text,0));
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 SELECT * INTO c FROM ff_private.ff360_cashbox_closings WHERE request_id=p_request;
 IF FOUND THEN
  IF ROW(c.branch_id,c.shift_id,c.counted_cash,c.difference_reason,c.closed_by) IS DISTINCT FROM ROW(p_branch,p_shift,p_counted,reason_value,auth.uid()) THEN RAISE EXCEPTION 'closing request conflict' USING ERRCODE='23505';END IF;
  PERFORM ff_private.ff360_financial_dev_guard(p_branch); RETURN c.id;
 END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=p_shift AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'shift unavailable' USING ERRCODE='42501';END IF;
 IF s.state<>'open' THEN RAISE EXCEPTION 'shift already closed' USING ERRCODE='55000';END IF;
 SELECT coalesce(sum(amount) FILTER(WHERE method='cash'),0),coalesce(sum(amount) FILTER(WHERE method='wallet'),0),coalesce(sum(amount) FILTER(WHERE method='bank'),0) INTO cash_in,wallet_net,bank_net FROM ff_private.ff360_pos_collections WHERE shift_id=s.id;
 SELECT coalesce(sum(amount) FILTER(WHERE method='cash'),0),wallet_net-coalesce(sum(amount) FILTER(WHERE method='wallet'),0),bank_net-coalesce(sum(amount) FILTER(WHERE method='bank'),0) INTO cash_out,wallet_net,bank_net FROM ff_private.ff360_pos_refunds WHERE shift_id=s.id;
 SELECT coalesce(sum(amount) FILTER(WHERE direction='in'),0),coalesce(sum(amount) FILTER(WHERE direction='out'),0) INTO voucher_in,voucher_out FROM ff_private.ff360_cashbox_vouchers WHERE shift_id=s.id;
 expected:=s.opening_cash+cash_in-cash_out+voucher_in-voucher_out;
 IF p_counted<>expected AND coalesce(length(reason_value),0)<5 THEN RAISE EXCEPTION 'cash discrepancy explanation required' USING ERRCODE='22023';END IF;
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_cashbox_closings(request_id,shift_id,branch_id,closed_by,opening_cash,cash_collections,cash_refunds,voucher_receipts,voucher_disbursements,wallet_net,bank_net,expected_cash,counted_cash,difference_reason)
 VALUES(p_request,s.id,p_branch,auth.uid(),s.opening_cash,cash_in,cash_out,voucher_in,voucher_out,wallet_net,bank_net,expected,p_counted,reason_value) RETURNING * INTO c;
 UPDATE ff_private.ff360_cashbox_shifts SET state='closed' WHERE id=s.id;
 PERFORM ff_private.ff360_financial_dev_guard(p_branch); RETURN c.id;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_cashbox_closing_insert_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;
BEGIN
 IF NEW.branch_id IS NULL OR NOT ff_private.ff360_manager_context(NEW.branch_id) OR NEW.closed_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'cashbox closing manager required' USING ERRCODE='42501';END IF;
 PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id);
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=NEW.shift_id AND branch_id=NEW.branch_id FOR UPDATE;
 IF NOT FOUND OR s.state<>'open' THEN RAISE EXCEPTION 'scoped open shift required' USING ERRCODE='55000';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY[NEW.opening_cash,NEW.cash_collections,NEW.cash_refunds,NEW.wallet_net,NEW.bank_net,NEW.expected_cash,NEW.counted_cash,NEW.voucher_receipts,NEW.voucher_disbursements]) a WHERE NOT ff_private.ff360_cashbox_finite_money(a)) OR NEW.counted_cash<0 OR NEW.expected_cash<0 OR (NEW.counted_cash<>NEW.expected_cash AND coalesce(length(btrim(NEW.difference_reason)),0) NOT BETWEEN 5 AND 500) THEN RAISE EXCEPTION 'invalid cashbox closing amounts or discrepancy evidence' USING ERRCODE='22023';END IF;
 NEW.closed_at:=clock_timestamp();PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id); RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_cashbox_open_dev_shift(p_branch uuid, p_opening uuid, p_approval_ref text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE d ff_private.ff360_cashbox_opening_drafts%ROWTYPE;s ff_private.ff360_cashbox_shifts%ROWTYPE; ref text:=btrim(p_approval_ref);
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF ref IS NULL OR length(ref) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'opening approval evidence required' USING ERRCODE='22023';END IF;
 SELECT * INTO d FROM ff_private.ff360_cashbox_opening_drafts WHERE id=p_opening AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'opening proposal unavailable' USING ERRCODE='42501';END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE opening_draft_id=d.id;
 IF FOUND THEN
  IF s.approval_ref IS DISTINCT FROM ref OR s.approved_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'approval conflict' USING ERRCODE='23505';END IF;
  PERFORM ff_private.ff360_financial_dev_guard(p_branch); RETURN s.id;
 END IF;
 IF d.business_date IS DISTINCT FROM public.ff_business_date(clock_timestamp()) OR NOT EXISTS(SELECT 1 FROM public.ff_luxe_cashier_desks k JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=k.code JOIN public.ff_profiles p ON p.user_id=a.user_id JOIN public.ff_user_branches ub ON ub.user_id=a.user_id AND ub.branch_id=k.branch_id WHERE k.code=d.desk_code AND k.branch_id=p_branch AND k.active AND p.user_id=d.cashier_id AND p.active AND p.role='cashier') THEN RAISE EXCEPTION 'current cashier and shift scope not verified' USING ERRCODE='22023';END IF;
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_cashbox_shifts(opening_draft_id,branch_id,desk_code,cashier_id,business_date,opening_cash,approved_by,approval_ref)
 VALUES(d.id,p_branch,d.desk_code,d.cashier_id,d.business_date,d.proposed_opening_cash,auth.uid(),ref) RETURNING * INTO s;
 PERFORM ff_private.ff360_financial_dev_guard(p_branch); RETURN s.id;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_cashbox_record_voucher_dev(p_request uuid, p_branch uuid, p_shift uuid, p_direction text, p_purpose text, p_amount numeric, p_document text, p_reason text, p_evidence text, p_approval text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE old ff_private.ff360_cashbox_vouchers%ROWTYPE;k uuid;digest text;doc text:=btrim(p_document);reason text:=btrim(p_reason);evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF p_request IS NULL OR p_branch IS NULL OR p_shift IS NULL OR p_direction IS NULL OR p_direction NOT IN ('in','out') OR p_purpose IS NULL OR p_purpose NOT IN ('custody_receipt','custody_return','operating_expense','owner_withdrawal','other_approved') OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity') OR p_amount<=0 OR p_amount<>round(p_amount,2) OR coalesce(length(doc),0) NOT BETWEEN 1 AND 160 OR coalesce(length(reason),0) NOT BETWEEN 5 AND 500 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit voucher evidence required' USING ERRCODE='22023';END IF;
 digest:=ff_private.ff360_cashbox_voucher_digest(p_branch,p_shift,p_direction,p_purpose,p_amount,doc,reason,evidence,approval);
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-cash-voucher:'||p_request::text,0));
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 SELECT * INTO old FROM ff_private.ff360_cashbox_vouchers WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.created_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'voucher request conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_cashbox_vouchers(request_id,request_hash,shift_id,branch_id,direction,purpose,amount,document_ref,reason,evidence_ref,approval_ref,created_by)
 VALUES(p_request,digest,p_shift,p_branch,p_direction,p_purpose,p_amount,doc,reason,evidence,approval,auth.uid()) RETURNING id INTO k;PERFORM ff_private.ff360_financial_dev_guard(p_branch); RETURN k;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_cashbox_shift_actor_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE c ff_private.ff360_cashbox_closings%ROWTYPE;
BEGIN
 IF NEW.branch_id IS NULL OR NOT ff_private.ff360_manager_context(NEW.branch_id) THEN RAISE EXCEPTION 'cashbox shift manager required' USING ERRCODE='42501';END IF;
 PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id);
 IF TG_OP='INSERT' THEN
  IF NEW.approved_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'opening approval actor mismatch' USING ERRCODE='42501';END IF;
  IF NEW.business_date IS DISTINCT FROM public.ff_business_date(clock_timestamp()) OR NOT ff_private.ff360_cashbox_finite_money(NEW.opening_cash) OR NEW.opening_cash NOT BETWEEN 0 AND 100000000000 OR coalesce(length(btrim(NEW.approval_ref)),0) NOT BETWEEN 5 AND 300 OR NEW.approval_ref IS DISTINCT FROM btrim(NEW.approval_ref) OR NOT EXISTS(SELECT 1 FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id JOIN public.ff_user_branches ub ON ub.user_id=a.user_id AND ub.branch_id=d.branch_id WHERE d.code=NEW.desk_code AND d.branch_id=NEW.branch_id AND d.active AND p.user_id=NEW.cashier_id AND p.role='cashier' AND p.active) THEN RAISE EXCEPTION 'current verified opening required' USING ERRCODE='22023';END IF;
  NEW.opened_at:=clock_timestamp();
 ELSE
  SELECT * INTO c FROM ff_private.ff360_cashbox_closings WHERE shift_id=OLD.id;
  IF NOT FOUND OR c.branch_id IS DISTINCT FROM NEW.branch_id OR c.closed_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'matching authorized closing required' USING ERRCODE='42501';END IF;
 END IF;
 PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id); RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_cashbox_voucher_insert_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;available numeric;digest text;
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id);
 IF NEW.created_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'voucher actor mismatch' USING ERRCODE='42501';END IF;
 IF NEW.request_id IS NULL OR NEW.document_ref IS DISTINCT FROM btrim(NEW.document_ref) OR NEW.reason IS DISTINCT FROM btrim(NEW.reason) OR NEW.evidence_ref IS DISTINCT FROM btrim(NEW.evidence_ref) OR NEW.approval_ref IS DISTINCT FROM btrim(NEW.approval_ref) THEN RAISE EXCEPTION 'noncanonical voucher evidence' USING ERRCODE='22023';END IF;
 digest:=ff_private.ff360_cashbox_voucher_digest(NEW.branch_id,NEW.shift_id,NEW.direction,NEW.purpose,NEW.amount,NEW.document_ref,NEW.reason,NEW.evidence_ref,NEW.approval_ref);
 IF NEW.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'voucher digest mismatch' USING ERRCODE='23514';END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=NEW.shift_id AND branch_id=NEW.branch_id AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(clock_timestamp()) THEN RAISE EXCEPTION 'current open cashbox required' USING ERRCODE='55000';END IF;
 IF NEW.direction='out' THEN
  available:=ff_private.ff360_cashbox_available_cash(s.id);
  IF available IS NULL OR available::text IN ('NaN','Infinity','-Infinity') OR available<NEW.amount THEN RAISE EXCEPTION 'insufficient development cash' USING ERRCODE='22023';END IF;
 END IF;
 NEW.created_at:=clock_timestamp();
 PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id); RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_financial_dev_guard(p_branch uuid)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
 IF ff_private.ff360_pos_draft_scope_current(p_branch) IS DISTINCT FROM true THEN RAISE EXCEPTION 'financial development manager scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate g WHERE g.singleton AND g.enabled AND g.acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'financial development gate disabled' USING ERRCODE='55000';END IF;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_pos_collect_dev(p_request uuid, p_branch uuid, p_invoice uuid, p_shift uuid, p_method text, p_amount numeric, p_ref text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;i ff_private.ff360_pos_invoices%ROWTYPE;c ff_private.ff360_pos_collections%ROWTYPE;paid numeric;ref text:=nullif(btrim(p_ref),'');
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF p_request IS NULL OR p_invoice IS NULL OR p_shift IS NULL OR p_method IS NULL OR p_method NOT IN ('cash','wallet','bank') OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity') OR p_amount<=0 OR p_amount<>round(p_amount,2) OR (p_method='cash' AND ref IS NOT NULL) OR (p_method<>'cash' AND coalesce(length(ref),0) NOT BETWEEN 1 AND 160) THEN RAISE EXCEPTION 'invalid collection' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-collection:'||p_request::text,0));
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 SELECT * INTO c FROM ff_private.ff360_pos_collections WHERE request_id=p_request;
 IF FOUND THEN
  IF ROW(c.branch_id,c.invoice_id,c.shift_id,c.method,c.amount,c.external_ref,c.collected_by) IS DISTINCT FROM ROW(p_branch,p_invoice,p_shift,p_method,p_amount,ref,auth.uid()) THEN RAISE EXCEPTION 'collection request conflict' USING ERRCODE='23505';END IF;
  PERFORM ff_private.ff360_financial_dev_guard(p_branch); RETURN c.id;
 END IF;
 -- Lock shift before invoice, consistent with issuance. Serialize all collections for an invoice.
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=p_shift AND branch_id=p_branch AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(clock_timestamp()) THEN RAISE EXCEPTION 'open shift required' USING ERRCODE='55000';END IF;
 SELECT * INTO i FROM ff_private.ff360_pos_invoices WHERE id=p_invoice AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'invoice not available' USING ERRCODE='42501';END IF;
 SELECT coalesce(sum(amount),0) INTO paid FROM ff_private.ff360_pos_collections WHERE invoice_id=i.id;
 IF paid+p_amount>i.total THEN RAISE EXCEPTION 'collection exceeds invoice balance' USING ERRCODE='22023';END IF;
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_pos_collections(request_id,invoice_id,shift_id,branch_id,collected_by,method,amount,external_ref)
 VALUES(p_request,i.id,s.id,p_branch,auth.uid(),p_method,p_amount,ref) RETURNING * INTO c;
 PERFORM ff_private.ff360_financial_dev_guard(p_branch); RETURN c.id;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_pos_issue_dev_invoice(p_request uuid, p_branch uuid, p_draft uuid, p_shift uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE d ff_private.ff360_pos_drafts%ROWTYPE;s ff_private.ff360_cashbox_shifts%ROWTYPE;i ff_private.ff360_pos_invoices%ROWTYPE;new_id uuid:=gen_random_uuid();h text;rows jsonb;linked jsonb;
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF p_request IS NULL OR p_draft IS NULL OR p_shift IS NULL THEN RAISE EXCEPTION 'invoice request incomplete' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-invoice:'||p_request::text,0));
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 SELECT * INTO i FROM ff_private.ff360_pos_invoices WHERE request_id=p_request;
 IF FOUND THEN
  IF ROW(i.branch_id,i.draft_id,i.shift_id,i.issued_by) IS DISTINCT FROM ROW(p_branch,p_draft,p_shift,auth.uid()) THEN RAISE EXCEPTION 'invoice request conflict' USING ERRCODE='23505';END IF;
  PERFORM ff_private.ff360_financial_dev_guard(p_branch); RETURN i.id;
 END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=p_shift AND branch_id=p_branch AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(clock_timestamp()) THEN RAISE EXCEPTION 'current open shift required' USING ERRCODE='55000';END IF;
 SELECT * INTO d FROM ff_private.ff360_pos_drafts WHERE id=p_draft AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'sale draft unavailable' USING ERRCODE='42501';END IF;
 IF d.channel='local' THEN
  SELECT snapshot_hash INTO STRICT h FROM ff_private.ff360_menu_sync_state WHERE singleton FOR SHARE;
  IF h IS DISTINCT FROM d.catalog_hash THEN RAISE EXCEPTION 'catalog revision changed' USING ERRCODE='22023';END IF;
  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('name',x->>'name','qty',x->'quantity','price',x->'unit_price','ff360_option_id',x->>'option_id','ff360_sku',x->>'sku','item_notes',x->>'notes','ff360_ref',x->>'meal_ref','ff360_addon_id',x->>'addon_id')) ORDER BY n) INTO rows FROM jsonb_array_elements(d.lines) WITH ORDINALITY e(x,n);
  IF ff_private.ff360_validate_menu_rows(rows,'priced')<>d.item_count THEN RAISE EXCEPTION 'local draft changed' USING ERRCODE='22023';END IF;
 ELSE
  linked:=ff_private.ff360_pos_create_linked_draft(d.request_id,p_branch,d.channel,coalesce(d.source_order_id,d.source_reservation_id));
  IF linked->>'id' IS DISTINCT FROM d.id::text OR linked->>'source_hash' IS DISTINCT FROM d.source_hash THEN RAISE EXCEPTION 'source snapshot changed' USING ERRCODE='22023';END IF;
 END IF;
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_pos_invoices(id,draft_id,request_id,shift_id,branch_id,issued_by,business_date,channel,technical_number,items_subtotal,delivery_fee,lines)
 VALUES(new_id,d.id,p_request,s.id,p_branch,auth.uid(),s.business_date,d.channel,'DEV-'||new_id::text,d.items_subtotal,d.delivery_fee,d.lines);
 PERFORM ff_private.ff360_financial_dev_guard(p_branch); RETURN new_id;
END $function$
;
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
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 SELECT * INTO r FROM ff_private.ff360_pos_refunds WHERE request_id=p_request;
 IF FOUND THEN
  IF ROW(r.branch_id,r.collection_id,r.shift_id,r.amount,r.reason,r.approval_ref,r.external_ref,r.approved_by) IS DISTINCT FROM ROW(p_branch,p_collection,p_shift,p_amount,reason_value,approval_value,ref,auth.uid()) THEN RAISE EXCEPTION 'refund request conflict' USING ERRCODE='23505';END IF;
  PERFORM ff_private.ff360_financial_dev_guard(p_branch); RETURN r.id;
 END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=p_shift AND branch_id=p_branch AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(clock_timestamp()) THEN RAISE EXCEPTION 'open shift required' USING ERRCODE='55000';END IF;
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
  SELECT ff_private.ff360_cashbox_available_cash(s.id) INTO available_cash;
  IF available_cash<p_amount THEN RAISE EXCEPTION 'insufficient development cash in refund shift' USING ERRCODE='22023';END IF;
 END IF;
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 INSERT INTO ff_private.ff360_pos_refunds(request_id,collection_id,invoice_id,shift_id,branch_id,approved_by,amount,method,external_ref,reason,approval_ref)
 VALUES(p_request,c.id,c.invoice_id,s.id,p_branch,auth.uid(),p_amount,c.method,ref,reason_value,approval_value) RETURNING * INTO r;
 PERFORM ff_private.ff360_financial_dev_guard(p_branch); RETURN r.id;
END $function$
;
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
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(clock_timestamp()) THEN RAISE EXCEPTION 'current open shift required' USING ERRCODE='55000';END IF;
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
  PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id); RETURN NEW;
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
 PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id); RETURN NEW;
END $function$
;
DO $guard$ BEGIN
 IF EXISTS(SELECT FROM pg_temp.ff360_financial_scope_before b LEFT JOIN pg_proc p USING(oid) WHERE p.oid IS NULL OR ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig) IS DISTINCT FROM ROW(b.proacl,b.proowner,b.provolatile,b.prosecdef,b.proconfig)) THEN RAISE EXCEPTION 'financial attributes changed';END IF;
END $guard$;
COMMIT;
