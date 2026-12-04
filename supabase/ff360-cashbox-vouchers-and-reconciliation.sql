-- F7/F8 decision 42: approved non-sale cash vouchers and consistent close/refund balances.
-- Development only, no GL posting or actual payment; supplier payments need dedicated linkage.
BEGIN;
CREATE TABLE ff_private.ff360_cashbox_vouchers(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),request_id uuid NOT NULL UNIQUE,request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 shift_id uuid NOT NULL REFERENCES ff_private.ff360_cashbox_shifts(id),branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 direction text NOT NULL CHECK(direction IN ('in','out')),purpose text NOT NULL CHECK(purpose IN ('custody_receipt','custody_return','operating_expense','owner_withdrawal','other_approved')),
 amount numeric(18,2) NOT NULL CHECK(amount>0 AND amount::text NOT IN ('NaN','Infinity','-Infinity')),
 document_ref text NOT NULL CHECK(length(btrim(document_ref)) BETWEEN 1 AND 160),reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 5 AND 500),
 evidence_ref text NOT NULL CHECK(length(btrim(evidence_ref)) BETWEEN 5 AND 300),approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 created_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development'),UNIQUE(branch_id,document_ref),
 CHECK((purpose='custody_receipt' AND direction='in') OR (purpose IN ('custody_return','operating_expense','owner_withdrawal') AND direction='out') OR purpose='other_approved'));
ALTER TABLE ff_private.ff360_cashbox_vouchers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_cashbox_vouchers FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_cashbox_voucher_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_cashbox_vouchers FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
ALTER TABLE ff_private.ff360_cashbox_closings ADD COLUMN voucher_receipts numeric(18,2) NOT NULL DEFAULT 0 CHECK(voucher_receipts>=0),ADD COLUMN voucher_disbursements numeric(18,2) NOT NULL DEFAULT 0 CHECK(voucher_disbursements>=0);
ALTER TABLE ff_private.ff360_cashbox_closings DROP CONSTRAINT ff360_cashbox_closings_check,ADD CONSTRAINT ff360_cashbox_closings_cash_integrity CHECK(expected_cash=opening_cash+cash_collections-cash_refunds+voucher_receipts-voucher_disbursements AND expected_cash>=0);
CREATE FUNCTION ff_private.ff360_cashbox_available_cash(p_shift uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $fn$
 SELECT s.opening_cash+coalesce((SELECT sum(x.amount) FROM ff_private.ff360_pos_collections x WHERE x.shift_id=s.id AND x.method='cash'),0)-coalesce((SELECT sum(y.amount) FROM ff_private.ff360_pos_refunds y WHERE y.shift_id=s.id AND y.method='cash'),0)+coalesce((SELECT sum(CASE WHEN v.direction='in' THEN v.amount ELSE -v.amount END) FROM ff_private.ff360_cashbox_vouchers v WHERE v.shift_id=s.id),0)
 FROM ff_private.ff360_cashbox_shifts s WHERE s.id=p_shift;
$fn$;
CREATE FUNCTION ff_private.ff360_cashbox_voucher_insert_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;
BEGIN
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=NEW.shift_id AND branch_id=NEW.branch_id AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(now()) THEN RAISE EXCEPTION 'current open cashbox required' USING ERRCODE='55000';END IF;
 IF NEW.direction='out' AND ff_private.ff360_cashbox_available_cash(s.id)<NEW.amount THEN RAISE EXCEPTION 'insufficient development cash' USING ERRCODE='22023';END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_cashbox_voucher_insert_guard BEFORE INSERT ON ff_private.ff360_cashbox_vouchers FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_cashbox_voucher_insert_guard();
CREATE FUNCTION ff_private.ff360_cashbox_record_voucher_dev(p_request uuid,p_branch uuid,p_shift uuid,p_direction text,p_purpose text,p_amount numeric,p_document text,p_reason text,p_evidence text,p_approval text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE old ff_private.ff360_cashbox_vouchers%ROWTYPE;k uuid;digest text;doc text:=btrim(p_document);reason text:=btrim(p_reason);evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(p_branch);
 IF p_request IS NULL OR p_branch IS NULL OR p_shift IS NULL OR p_direction IS NULL OR p_direction NOT IN ('in','out') OR p_purpose IS NULL OR p_purpose NOT IN ('custody_receipt','custody_return','operating_expense','owner_withdrawal','other_approved') OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity') OR p_amount<=0 OR p_amount<>round(p_amount,2) OR coalesce(length(doc),0) NOT BETWEEN 1 AND 160 OR coalesce(length(reason),0) NOT BETWEEN 5 AND 500 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit voucher evidence required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'shift',p_shift,'direction',p_direction,'purpose',p_purpose,'amount',p_amount,'document',doc,'reason',reason,'evidence',evidence,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-cash-voucher:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_cashbox_vouchers WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.created_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'voucher request conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 INSERT INTO ff_private.ff360_cashbox_vouchers(request_id,request_hash,shift_id,branch_id,direction,purpose,amount,document_ref,reason,evidence_ref,approval_ref,created_by)
 VALUES(p_request,digest,p_shift,p_branch,p_direction,p_purpose,p_amount,doc,reason,evidence,approval,auth.uid()) RETURNING id INTO k;RETURN k;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_cashbox_available_cash(uuid),ff_private.ff360_cashbox_voucher_insert_guard(),ff_private.ff360_cashbox_record_voucher_dev(uuid,uuid,uuid,text,text,numeric,text,text,text,text) FROM PUBLIC,anon,authenticated,service_role;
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
 SELECT * INTO c FROM ff_private.ff360_cashbox_closings WHERE request_id=p_request;
 IF FOUND THEN
  IF ROW(c.branch_id,c.shift_id,c.counted_cash,c.difference_reason,c.closed_by) IS DISTINCT FROM ROW(p_branch,p_shift,p_counted,reason_value,auth.uid()) THEN RAISE EXCEPTION 'closing request conflict' USING ERRCODE='23505';END IF;
  RETURN c.id;
 END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=p_shift AND branch_id=p_branch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'shift unavailable' USING ERRCODE='42501';END IF;
 IF s.state<>'open' THEN RAISE EXCEPTION 'shift already closed' USING ERRCODE='55000';END IF;
 SELECT coalesce(sum(amount) FILTER(WHERE method='cash'),0),coalesce(sum(amount) FILTER(WHERE method='wallet'),0),coalesce(sum(amount) FILTER(WHERE method='bank'),0) INTO cash_in,wallet_net,bank_net FROM ff_private.ff360_pos_collections WHERE shift_id=s.id;
 SELECT coalesce(sum(amount) FILTER(WHERE method='cash'),0),wallet_net-coalesce(sum(amount) FILTER(WHERE method='wallet'),0),bank_net-coalesce(sum(amount) FILTER(WHERE method='bank'),0) INTO cash_out,wallet_net,bank_net FROM ff_private.ff360_pos_refunds WHERE shift_id=s.id;
 SELECT coalesce(sum(amount) FILTER(WHERE direction='in'),0),coalesce(sum(amount) FILTER(WHERE direction='out'),0) INTO voucher_in,voucher_out FROM ff_private.ff360_cashbox_vouchers WHERE shift_id=s.id;
 expected:=s.opening_cash+cash_in-cash_out+voucher_in-voucher_out;
 IF p_counted<>expected AND coalesce(length(reason_value),0)<5 THEN RAISE EXCEPTION 'cash discrepancy explanation required' USING ERRCODE='22023';END IF;
 INSERT INTO ff_private.ff360_cashbox_closings(request_id,shift_id,branch_id,closed_by,opening_cash,cash_collections,cash_refunds,voucher_receipts,voucher_disbursements,wallet_net,bank_net,expected_cash,counted_cash,difference_reason)
 VALUES(p_request,s.id,p_branch,auth.uid(),s.opening_cash,cash_in,cash_out,voucher_in,voucher_out,wallet_net,bank_net,expected,p_counted,reason_value) RETURNING * INTO c;
 UPDATE ff_private.ff360_cashbox_shifts SET state='closed' WHERE id=s.id;
 RETURN c.id;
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
  SELECT ff_private.ff360_cashbox_available_cash(s.id) INTO available_cash;
  IF available_cash<p_amount THEN RAISE EXCEPTION 'insufficient development cash in refund shift' USING ERRCODE='22023';END IF;
 END IF;
 INSERT INTO ff_private.ff360_pos_refunds(request_id,collection_id,invoice_id,shift_id,branch_id,approved_by,amount,method,external_ref,reason,approval_ref)
 VALUES(p_request,c.id,c.invoice_id,s.id,p_branch,auth.uid(),p_amount,c.method,ref,reason_value,approval_value) RETURNING * INTO r;
 RETURN r.id;
END $function$
;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;b2 uuid;ca uuid;desk text;shift_key uuid;opening jsonb;req uuid:=gen_random_uuid();voucher uuid;close_key uuid;dt date:=public.ff_business_date(now());draft uuid;inv uuid;pay uuid;items jsonb;total numeric;
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT d.branch_id,d.code,p.user_id INTO b,desk,ca FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE d.active AND p.active AND p.role='cashier' AND ff_private.ff360_is_operating_branch(d.branch_id) ORDER BY d.code LIMIT 1;
 SELECT id INTO b2 FROM public.ff_branches WHERE id<>b AND active AND ff_private.ff360_is_operating_branch(id) LIMIT 1;
 IF m IS NULL OR ca IS NULL OR b2 IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_financial_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 opening:=ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,dt,'QA-'||gen_random_uuid()::text,300,'QA evidence');
 shift_key:=ff_private.ff360_cashbox_open_dev_shift(b,(opening->>'id')::uuid,'QA approval');
 voucher:=ff_private.ff360_cashbox_record_voucher_dev(req,b,shift_key,'in','custody_receipt',100,'QA-CASH-1','QA receipt','QA evidence','QA approval');
 IF voucher IS DISTINCT FROM ff_private.ff360_cashbox_record_voucher_dev(req,b,shift_key,'in','custody_receipt',100,'QA-CASH-1','QA receipt','QA evidence','QA approval') THEN RAISE EXCEPTION 'voucher replay failed';END IF;
 PERFORM ff_private.ff360_cashbox_record_voucher_dev(gen_random_uuid(),b,shift_key,'out','operating_expense',250,'QA-CASH-2','QA expense','QA evidence','QA approval');
 IF ff_private.ff360_cashbox_available_cash(shift_key)<>150 THEN RAISE EXCEPTION 'cash available mismatch';END IF;
 BEGIN PERFORM ff_private.ff360_cashbox_record_voucher_dev(gen_random_uuid(),b,shift_key,'out','owner_withdrawal',151,'QA-CASH-3','QA withdrawal','QA evidence','QA approval');RAISE EXCEPTION 'cash overdraft accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_cashbox_record_voucher_dev(gen_random_uuid(),b2,shift_key,'in','custody_receipt',100,'QA-CASH-4','QA receipt','QA evidence','QA approval');RAISE EXCEPTION 'wrong branch accepted';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_cashbox_record_voucher_dev(gen_random_uuid(),b,shift_key,'in','custody_receipt',100,'QA-CASH-1','QA receipt','QA evidence','QA approval');RAISE EXCEPTION 'duplicate document accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 SELECT jsonb_build_array(jsonb_build_object('name',i.name,'qty',1,'price',i.price,'ff360_option_id',a.option_id,'ff360_sku',a.sku)) INTO STRICT items FROM ff_private.ff360_menu_sync_map a JOIN public.ff_menu_items i ON i.id=a.luxe_item_id WHERE a.option_id='m1';
 opening:=ff_private.ff360_pos_create_local_draft(gen_random_uuid(),b,items);draft:=(opening->>'id')::uuid;total:=(opening->>'items_subtotal')::numeric;
 inv:=ff_private.ff360_pos_issue_dev_invoice(gen_random_uuid(),b,draft,shift_key);
 pay:=ff_private.ff360_pos_collect_dev(gen_random_uuid(),b,inv,shift_key,'cash',total);
 PERFORM ff_private.ff360_cashbox_record_voucher_dev(gen_random_uuid(),b,shift_key,'out','owner_withdrawal',total,'QA-CASH-5','QA withdrawal','QA evidence','QA approval');
 BEGIN PERFORM ff_private.ff360_pos_refund_dev(gen_random_uuid(),b,pay,shift_key,151,'QA refund','QA approval');RAISE EXCEPTION 'refund ignored voucher cash';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 PERFORM ff_private.ff360_pos_refund_dev(gen_random_uuid(),b,pay,shift_key,50,'QA refund','QA approval');
 close_key:=ff_private.ff360_cashbox_close_dev(gen_random_uuid(),b,shift_key,100,NULL);
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_closings WHERE id=close_key AND expected_cash=100 AND difference=0 AND voucher_receipts=100 AND voucher_disbursements=250+total AND cash_refunds=50) THEN RAISE EXCEPTION 'closing reconciliation failed';END IF;
 BEGIN PERFORM ff_private.ff360_cashbox_record_voucher_dev(gen_random_uuid(),b,shift_key,'in','custody_receipt',100,'QA-CASH-6','QA receipt','QA evidence','QA approval');RAISE EXCEPTION 'closed shift write accepted';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback cash voucher QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_vouchers) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_closings) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;