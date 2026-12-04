-- F7 storage boundary: retain existing private voucher command, current-shift lock, unique request/document and immutable history.
-- No new permissions, financial activation, or real rows. Existing empty development table is a precondition for canonical digest change.
DO $pre$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_cashbox_record_voucher_dev(uuid,uuid,uuid,text,text,numeric,text,text,text,text)'::regprocedure)) <> '1a8c6d78ff136283c3193bc17ba7766d'
 OR md5(pg_get_functiondef('ff_private.ff360_cashbox_voucher_insert_guard()'::regprocedure)) <> '428d14530131ce0c84081ad95efa784a'
 THEN RAISE EXCEPTION 'Voucher source changed; reconcile';END IF;
 LOCK TABLE ff_private.ff360_cashbox_vouchers IN SHARE ROW EXCLUSIVE MODE;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_vouchers) THEN RAISE EXCEPTION 'Historical voucher digests require explicit compatibility review';END IF;
 IF to_regprocedure('ff_private.ff360_cashbox_voucher_digest(uuid,uuid,text,text,numeric,text,text,text,text)') IS NOT NULL THEN RAISE EXCEPTION 'Existing helper requires reconciliation';END IF;
END $pre$;
CREATE FUNCTION ff_private.ff360_cashbox_voucher_digest(p_branch uuid,p_shift uuid,p_direction text,p_purpose text,p_amount numeric,p_document text,p_reason text,p_evidence text,p_approval text)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
BEGIN
 IF p_branch IS NULL OR p_shift IS NULL OR p_direction IS NULL OR p_purpose IS NULL OR NOT coalesce((p_purpose='custody_receipt' AND p_direction='in') OR (p_purpose IN ('custody_return','operating_expense','owner_withdrawal') AND p_direction='out') OR (p_purpose='other_approved' AND p_direction IN ('in','out')),false)
 OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity') OR p_amount<=0 OR p_amount>9999999999999999.99 OR p_amount<>round(p_amount,2)
 OR coalesce(length(btrim(p_document)),0) NOT BETWEEN 1 AND 160 OR coalesce(length(btrim(p_reason)),0) NOT BETWEEN 5 AND 500 OR coalesce(length(btrim(p_evidence)),0) NOT BETWEEN 5 AND 300 OR coalesce(length(btrim(p_approval)),0) NOT BETWEEN 5 AND 300
 THEN RAISE EXCEPTION 'invalid voucher binding' USING ERRCODE='22023';END IF;
 RETURN encode(extensions.digest(jsonb_build_object('branch',p_branch,'shift',p_shift,'direction',p_direction,'purpose',p_purpose,'amount',trim_scale(p_amount),'document',btrim(p_document),'reason',btrim(p_reason),'evidence',btrim(p_evidence),'approval',btrim(p_approval))::text,'sha256'),'hex');
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_cashbox_voucher_digest(uuid,uuid,text,text,numeric,text,text,text,text) FROM PUBLIC,anon,authenticated,service_role;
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
 SELECT * INTO old FROM ff_private.ff360_cashbox_vouchers WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.created_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'voucher request conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 INSERT INTO ff_private.ff360_cashbox_vouchers(request_id,request_hash,shift_id,branch_id,direction,purpose,amount,document_ref,reason,evidence_ref,approval_ref,created_by)
 VALUES(p_request,digest,p_shift,p_branch,p_direction,p_purpose,p_amount,doc,reason,evidence,approval,auth.uid()) RETURNING id INTO k;RETURN k;
END $function$;
CREATE OR REPLACE FUNCTION ff_private.ff360_cashbox_voucher_insert_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE s ff_private.ff360_cashbox_shifts%ROWTYPE;available numeric;digest text;
BEGIN
 PERFORM ff_private.ff360_financial_dev_guard(NEW.branch_id);
 IF NEW.created_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'voucher actor mismatch' USING ERRCODE='42501';END IF;
 IF NEW.request_id IS NULL OR NEW.document_ref IS DISTINCT FROM btrim(NEW.document_ref) OR NEW.reason IS DISTINCT FROM btrim(NEW.reason) OR NEW.evidence_ref IS DISTINCT FROM btrim(NEW.evidence_ref) OR NEW.approval_ref IS DISTINCT FROM btrim(NEW.approval_ref) THEN RAISE EXCEPTION 'noncanonical voucher evidence' USING ERRCODE='22023';END IF;
 digest:=ff_private.ff360_cashbox_voucher_digest(NEW.branch_id,NEW.shift_id,NEW.direction,NEW.purpose,NEW.amount,NEW.document_ref,NEW.reason,NEW.evidence_ref,NEW.approval_ref);
 IF NEW.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'voucher digest mismatch' USING ERRCODE='23514';END IF;
 SELECT * INTO s FROM ff_private.ff360_cashbox_shifts WHERE id=NEW.shift_id AND branch_id=NEW.branch_id AND state='open' FOR UPDATE;
 IF NOT FOUND OR s.business_date IS DISTINCT FROM public.ff_business_date(now()) THEN RAISE EXCEPTION 'current open cashbox required' USING ERRCODE='55000';END IF;
 IF NEW.direction='out' THEN
  available:=ff_private.ff360_cashbox_available_cash(s.id);
  IF available IS NULL OR available::text IN ('NaN','Infinity','-Infinity') OR available<NEW.amount THEN RAISE EXCEPTION 'insufficient development cash' USING ERRCODE='22023';END IF;
 END IF;
 NEW.created_at:=clock_timestamp();
 RETURN NEW;
END $fn$;
DO $qa$
DECLARE u uuid:=gen_random_uuid(); v uuid:=gen_random_uuid(); d text; n numeric;
BEGIN
 d:=ff_private.ff360_cashbox_voucher_digest(u,v,'in','custody_receipt',12,'QA doc','QA reason','QA evidence','QA approval');
 IF d IS DISTINCT FROM ff_private.ff360_cashbox_voucher_digest(u,v,'in','custody_receipt',12.00,' QA doc ','QA reason','QA evidence','QA approval') THEN RAISE EXCEPTION 'Amount or evidence canonicalization failed';END IF;
 IF d=ff_private.ff360_cashbox_voucher_digest(u,v,'in','custody_receipt',12,'QA doc','QA reason','QA evidence','QA approval changed') OR d=ff_private.ff360_cashbox_voucher_digest(u,u,'in','custody_receipt',12,'QA doc','QA reason','QA evidence','QA approval') THEN RAISE EXCEPTION 'Approval or shift not bound';END IF;
 FOREACH n IN ARRAY ARRAY[0::numeric,-1::numeric,1.001::numeric,'NaN'::numeric,'Infinity'::numeric,10000000000000000::numeric] LOOP
  BEGIN PERFORM ff_private.ff360_cashbox_voucher_digest(u,v,'in','custody_receipt',n,'QA doc','QA reason','QA evidence','QA approval');RAISE EXCEPTION 'Invalid amount accepted';EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
 END LOOP;
 BEGIN PERFORM ff_private.ff360_cashbox_voucher_digest(u,v,'in','owner_withdrawal',12,'QA doc','QA reason','QA evidence','QA approval');RAISE EXCEPTION 'Invalid purpose accepted';EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_cashbox_voucher_digest(u,v,'out','other_approved',12,'QA doc','QA reason','QA evidence',NULL);RAISE EXCEPTION 'Missing approval accepted';EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_cashbox_record_voucher_dev(u,v,u,'in','custody_receipt',12,'QA doc','QA reason','QA evidence','QA approval');RAISE EXCEPTION 'Unbound command accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 BEGIN INSERT INTO ff_private.ff360_cashbox_vouchers(request_id,request_hash,shift_id,branch_id,direction,purpose,amount,document_ref,reason,evidence_ref,approval_ref,created_by) VALUES(u,d,v,u,'in','custody_receipt',12,'QA doc','QA reason','QA evidence','QA approval',u);RAISE EXCEPTION 'Unbound storage accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 IF EXISTS(SELECT 1 FROM pg_roles r CROSS JOIN pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE r.rolname IN ('anon','authenticated','service_role') AND n.nspname='ff_private' AND p.proname IN ('ff360_cashbox_voucher_digest','ff360_cashbox_record_voucher_dev','ff360_cashbox_voucher_insert_guard') AND has_function_privilege(r.rolname,p.oid,'EXECUTE')) THEN RAISE EXCEPTION 'Unexpected client execute';END IF;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_vouchers) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'Unexpected fixture or gate state';END IF;
END $qa$;
