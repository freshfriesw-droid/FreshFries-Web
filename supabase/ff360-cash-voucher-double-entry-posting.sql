-- F7/F8: map actual cash vouchers to one existing journal, explicit approved account mapping.
-- Accounting reversal is not a physical cash movement. No commercial data or permissions.
BEGIN;
CREATE TABLE ff_private.ff360_voucher_gl_maps(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 direction text NOT NULL CHECK(direction IN ('in','out')),purpose text NOT NULL CHECK(purpose IN ('custody_receipt','custody_return','operating_expense','owner_withdrawal','other_approved')),
 cash_account_id uuid NOT NULL REFERENCES ff_private.ff360_gl_accounts(id),counter_account_id uuid NOT NULL REFERENCES ff_private.ff360_gl_accounts(id),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),active boolean NOT NULL DEFAULT true,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),CHECK(cash_account_id<>counter_account_id),
 CHECK((purpose='custody_receipt' AND direction='in') OR (purpose IN ('custody_return','operating_expense','owner_withdrawal') AND direction='out') OR purpose='other_approved'));
ALTER TABLE ff_private.ff360_voucher_gl_maps ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_voucher_gl_maps FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_voucher_gl_map_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'mapping history immutable' USING ERRCODE='55000';END IF;
 IF TG_OP='UPDATE' AND (to_jsonb(OLD)-'active') IS DISTINCT FROM (to_jsonb(NEW)-'active') THEN RAISE EXCEPTION 'new mapping version required' USING ERRCODE='55000';END IF;
 IF NOT ff_private.ff360_is_operating_branch(NEW.branch_id) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts WHERE id=NEW.cash_account_id AND active AND account_class='asset') OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts WHERE id=NEW.counter_account_id AND active AND (NEW.purpose<>'operating_expense' OR account_class='expense') AND (NEW.purpose<>'owner_withdrawal' OR account_class IN ('asset','equity'))) THEN RAISE EXCEPTION 'invalid voucher account classification' USING ERRCODE='22023';END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_voucher_gl_map_guard BEFORE INSERT OR UPDATE OR DELETE ON ff_private.ff360_voucher_gl_maps FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_voucher_gl_map_guard();
ALTER TABLE ff_private.ff360_gl_entries ADD COLUMN source_cash_voucher_id uuid UNIQUE REFERENCES ff_private.ff360_cashbox_vouchers(id),ADD COLUMN source_voucher_map_id uuid REFERENCES ff_private.ff360_voucher_gl_maps(id);
ALTER TABLE ff_private.ff360_gl_entries DROP CONSTRAINT ff360_gl_entries_source_kind_check,DROP CONSTRAINT ff360_gl_entries_source_integrity_check,
ADD CONSTRAINT ff360_gl_entries_source_kind_check CHECK(source_kind IN ('invoice','collection','refund','manual','reversal','purchase_match','supplier_payment','cash_voucher')),
ADD CONSTRAINT ff360_gl_entries_source_integrity_check CHECK((source_cash_voucher_id IS NULL AND source_voucher_map_id IS NULL AND ((((source_supplier_payment_id IS NULL) AND (((source_purchase_match_id IS NULL) AND (source_purchase_map_id IS NULL) AND (((source_kind = 'invoice'::text) AND (source_invoice_id IS NOT NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL)) OR ((source_kind = 'collection'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NOT NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL)) OR ((source_kind = 'refund'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NOT NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL)) OR ((source_kind = 'manual'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NOT NULL) AND ((length(btrim(manual_ref)) >= 1) AND (length(btrim(manual_ref)) <= 160)) AND (reversal_of IS NULL)) OR ((source_kind = 'reversal'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NOT NULL)))) OR ((source_kind = 'purchase_match'::text) AND (source_purchase_match_id IS NOT NULL) AND (source_purchase_map_id IS NOT NULL) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL)))) OR ((source_kind = 'supplier_payment'::text) AND (source_supplier_payment_id IS NOT NULL) AND (source_purchase_match_id IS NULL) AND (source_purchase_map_id IS NULL) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL))))) OR (source_kind='cash_voucher' AND source_cash_voucher_id IS NOT NULL AND source_voucher_map_id IS NOT NULL AND source_invoice_id IS NULL AND source_collection_id IS NULL AND source_refund_id IS NULL AND source_purchase_match_id IS NULL AND source_purchase_map_id IS NULL AND source_supplier_payment_id IS NULL AND manual_ref IS NULL AND reversal_of IS NULL));
CREATE OR REPLACE FUNCTION ff_private.ff360_gl_validate_balance()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE entry_key uuid; e ff_private.ff360_gl_entries%ROWTYPE; n int; dr numeric;cr numeric; source_total numeric; source_branch uuid; source_date date; original ff_private.ff360_gl_entries%ROWTYPE; purchase_map ff_private.ff360_purchase_gl_maps%ROWTYPE; payment ff_private.ff360_supplier_payment_evidence%ROWTYPE; voucher ff_private.ff360_cashbox_vouchers%ROWTYPE; vm ff_private.ff360_voucher_gl_maps%ROWTYPE;
BEGIN
 IF TG_TABLE_NAME='ff360_gl_entries' THEN entry_key:=NEW.id; ELSE entry_key:=NEW.entry_id;END IF;
 SELECT * INTO e FROM ff_private.ff360_gl_entries WHERE id=entry_key;
 SELECT count(*),coalesce(sum(debit),0),coalesce(sum(credit),0) INTO n,dr,cr FROM ff_private.ff360_gl_lines WHERE entry_id=entry_key;
 IF e.sealed IS DISTINCT FROM true OR n NOT BETWEEN 2 AND 100 OR dr<=0 OR dr<>cr THEN RAISE EXCEPTION 'journal entry must be sealed and balanced' USING ERRCODE='23514';END IF;
 IF e.source_kind='invoice' THEN SELECT i.total,i.branch_id,i.business_date INTO source_total,source_branch,source_date FROM ff_private.ff360_pos_invoices i WHERE i.id=e.source_invoice_id;
 ELSIF e.source_kind='collection' THEN SELECT c.amount,c.branch_id,s.business_date INTO source_total,source_branch,source_date FROM ff_private.ff360_pos_collections c JOIN ff_private.ff360_cashbox_shifts s ON s.id=c.shift_id WHERE c.id=e.source_collection_id;
 ELSIF e.source_kind='refund' THEN SELECT r.amount,r.branch_id,s.business_date INTO source_total,source_branch,source_date FROM ff_private.ff360_pos_refunds r JOIN ff_private.ff360_cashbox_shifts s ON s.id=r.shift_id WHERE r.id=e.source_refund_id;
 ELSIF e.source_kind='purchase_match' THEN
  SELECT i.invoice_total,i.branch_id,i.invoice_date INTO source_total,source_branch,source_date FROM ff_private.ff360_purchase_invoice_matches i WHERE i.id=e.source_purchase_match_id AND i.sealed;
  SELECT * INTO purchase_map FROM ff_private.ff360_purchase_gl_maps WHERE id=e.source_purchase_map_id;
  IF NOT FOUND OR purchase_map.branch_id IS DISTINCT FROM e.branch_id OR n<>2 OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_lines WHERE entry_id=e.id AND line_no=1 AND account_id=purchase_map.debit_account_id AND debit=dr AND credit=0) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_lines WHERE entry_id=e.id AND line_no=2 AND account_id=purchase_map.payable_account_id AND credit=cr AND debit=0) THEN RAISE EXCEPTION 'purchase journal account mapping mismatch' USING ERRCODE='23514';END IF;
 ELSIF e.source_kind='supplier_payment' THEN
  SELECT * INTO payment FROM ff_private.ff360_supplier_payment_evidence WHERE id=e.source_supplier_payment_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'supplier payment source missing' USING ERRCODE='23514';END IF;
  source_total:=payment.amount;source_branch:=payment.branch_id;source_date:=payment.business_date;
  IF n<>2 OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_lines WHERE entry_id=e.id AND line_no=1 AND account_id=payment.payable_account_id AND debit=dr AND credit=0) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_lines WHERE entry_id=e.id AND line_no=2 AND account_id=payment.funding_account_id AND credit=cr AND debit=0) THEN RAISE EXCEPTION 'supplier payment journal mapping mismatch' USING ERRCODE='23514';END IF;
  PERFORM ff_private.ff360_validate_supplier_payment_event(payment.id);
 ELSIF e.source_kind='cash_voucher' THEN
 SELECT * INTO STRICT voucher FROM ff_private.ff360_cashbox_vouchers WHERE id=e.source_cash_voucher_id;
 SELECT * INTO STRICT vm FROM ff_private.ff360_voucher_gl_maps WHERE id=e.source_voucher_map_id;
 SELECT business_date INTO source_date FROM ff_private.ff360_cashbox_shifts WHERE id=voucher.shift_id;
 source_total:=voucher.amount;source_branch:=voucher.branch_id;
 IF vm.branch_id IS DISTINCT FROM voucher.branch_id OR vm.direction IS DISTINCT FROM voucher.direction OR vm.purpose IS DISTINCT FROM voucher.purpose OR n<>2 OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_lines WHERE entry_id=e.id AND line_no=1 AND debit=dr AND credit=0 AND account_id=CASE WHEN voucher.direction='in' THEN vm.cash_account_id ELSE vm.counter_account_id END) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_lines WHERE entry_id=e.id AND line_no=2 AND debit=0 AND credit=cr AND account_id=CASE WHEN voucher.direction='in' THEN vm.counter_account_id ELSE vm.cash_account_id END) THEN RAISE EXCEPTION 'cash voucher mapping mismatch' USING ERRCODE='23514';END IF;
 ELSIF e.source_kind='reversal' THEN
  SELECT * INTO original FROM ff_private.ff360_gl_entries WHERE id=e.reversal_of;
  IF original.source_kind='purchase_match' AND ff_private.ff360_supplier_paid_amount(original.id)>0 THEN RAISE EXCEPTION 'reverse active supplier payments first' USING ERRCODE='23514';END IF;
  IF original.sealed IS DISTINCT FROM true OR original.source_kind='reversal' OR original.branch_id IS DISTINCT FROM e.branch_id OR original.business_date>e.business_date OR (SELECT count(*) FROM ff_private.ff360_gl_lines WHERE entry_id=original.id)<>n OR EXISTS(
  SELECT 1 FROM ff_private.ff360_gl_lines a LEFT JOIN ff_private.ff360_gl_lines b ON b.entry_id=e.id AND b.line_no=a.line_no WHERE a.entry_id=original.id AND (b.id IS NULL OR ROW(a.account_id,a.account_code_snapshot,a.account_name_snapshot,a.debit,a.credit) IS DISTINCT FROM ROW(b.account_id,b.account_code_snapshot,b.account_name_snapshot,b.credit,b.debit))) THEN RAISE EXCEPTION 'reversal is not an exact inverse' USING ERRCODE='23514';END IF;
 END IF;
 IF e.source_kind IN ('invoice','collection','refund','purchase_match','supplier_payment','cash_voucher') AND (source_total IS DISTINCT FROM dr OR source_branch IS DISTINCT FROM e.branch_id OR source_date IS DISTINCT FROM e.business_date) THEN RAISE EXCEPTION 'journal does not match source event' USING ERRCODE='23514';END IF;
 RETURN NULL;
END $function$
;
CREATE FUNCTION ff_private.ff360_gl_post_cash_voucher_dev(p_request uuid,p_branch uuid,p_voucher uuid,p_map uuid,p_approval text) RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE v ff_private.ff360_cashbox_vouchers%ROWTYPE; m ff_private.ff360_voucher_gl_maps%ROWTYPE; ca ff_private.ff360_gl_accounts%ROWTYPE; co ff_private.ff360_gl_accounts%ROWTYPE; old ff_private.ff360_gl_entries%ROWTYPE; dt date; k uuid; digest text; approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 IF p_request IS NULL OR p_branch IS NULL OR p_voucher IS NULL OR p_map IS NULL OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit mapping and approval required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'voucher',p_voucher,'map',p_map,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-gl:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_gl_entries WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.created_by IS DISTINCT FROM auth.uid() OR old.source_kind<>'cash_voucher' OR NOT old.sealed THEN RAISE EXCEPTION 'voucher posting conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 SELECT * INTO v FROM ff_private.ff360_cashbox_vouchers WHERE id=p_voucher AND branch_id=p_branch FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'voucher unavailable in branch' USING ERRCODE='22023';END IF;
 SELECT * INTO m FROM ff_private.ff360_voucher_gl_maps WHERE id=p_map AND branch_id=p_branch AND active AND direction=v.direction AND purpose=v.purpose FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'approved voucher mapping unavailable' USING ERRCODE='22023';END IF;
 SELECT * INTO ca FROM ff_private.ff360_gl_accounts WHERE id=m.cash_account_id AND active AND account_class='asset' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'cash account unavailable' USING ERRCODE='22023';END IF;
 SELECT * INTO co FROM ff_private.ff360_gl_accounts WHERE id=m.counter_account_id AND active AND (v.purpose<>'operating_expense' OR account_class='expense') AND (v.purpose<>'owner_withdrawal' OR account_class IN ('asset','equity')) FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'counter account unavailable' USING ERRCODE='22023';END IF;
 SELECT business_date INTO STRICT dt FROM ff_private.ff360_cashbox_shifts WHERE id=v.shift_id AND branch_id=p_branch;
 INSERT INTO ff_private.ff360_gl_entries(request_id,request_hash,branch_id,business_date,created_by,description,approval_ref,source_kind,source_cash_voucher_id,source_voucher_map_id)
 VALUES(p_request,digest,p_branch,dt,auth.uid(),'Approved cash voucher - development only',approval,'cash_voucher',v.id,m.id) RETURNING id INTO k;
 IF v.direction='in' THEN
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit) VALUES(k,1,ca.id,ca.code,ca.name,v.amount,0),(k,2,co.id,co.code,co.name,0,v.amount);
 ELSE
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit) VALUES(k,1,co.id,co.code,co.name,v.amount,0),(k,2,ca.id,ca.code,ca.name,0,v.amount);
 END IF;
 UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=k;RETURN k;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_voucher_gl_map_guard(),ff_private.ff360_gl_post_cash_voucher_dev(uuid,uuid,uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE VIEW ff_private.ff360_voucher_posting_review WITH(security_invoker=true,security_barrier=true) AS
SELECT v.id voucher_id,v.branch_id,v.shift_id,v.purpose,v.direction,v.amount,e.id journal_id,r.id reversal_id,
 CASE WHEN r.id IS NOT NULL THEN 'reversed_accounting_review_cash_unchanged' WHEN e.id IS NOT NULL THEN 'posted_development' ELSE 'unposted' END posting_status
FROM ff_private.ff360_cashbox_vouchers v LEFT JOIN ff_private.ff360_gl_entries e ON e.source_cash_voucher_id=v.id AND e.sealed LEFT JOIN ff_private.ff360_gl_entries r ON r.reversal_of=e.id AND r.sealed;
REVOKE ALL ON ff_private.ff360_voucher_posting_review FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;ca uuid;desk text;sh uuid;opening jsonb;v uuid;cash uuid;expense uuid;equity uuid;mp uuid;entry uuid;req uuid:=gen_random_uuid();dt date:=public.ff_business_date(now());
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT d.branch_id,d.code,p.user_id INTO b,desk,ca FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE d.active AND p.active AND p.role='cashier' AND ff_private.ff360_is_operating_branch(d.branch_id) ORDER BY d.code LIMIT 1;
 IF m IS NULL OR ca IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_financial_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 UPDATE ff_private.ff360_gl_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 opening:=ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,dt,'QA-'||gen_random_uuid()::text,300,'QA evidence');sh:=ff_private.ff360_cashbox_open_dev_shift(b,(opening->>'id')::uuid,'QA approval');
 v:=ff_private.ff360_cashbox_record_voucher_dev(gen_random_uuid(),b,sh,'out','operating_expense',100,'QA-GL-V','QA expense','QA evidence','QA approval');
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-V-CASH','QA cash','asset','QA only') RETURNING id INTO cash;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-V-EXP','QA expense','expense','QA only') RETURNING id INTO expense;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-V-EQ','QA equity','equity','QA only') RETURNING id INTO equity;
 BEGIN INSERT INTO ff_private.ff360_voucher_gl_maps(branch_id,direction,purpose,cash_account_id,counter_account_id,approval_ref) VALUES(b,'out','owner_withdrawal',cash,expense,'QA mapping');RAISE EXCEPTION 'withdrawal classified as expense';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 INSERT INTO ff_private.ff360_voucher_gl_maps(branch_id,direction,purpose,cash_account_id,counter_account_id,approval_ref) VALUES(b,'out','operating_expense',cash,expense,'QA mapping') RETURNING id INTO mp;
 entry:=ff_private.ff360_gl_post_cash_voucher_dev(req,b,v,mp,'QA approval');
 IF entry IS DISTINCT FROM ff_private.ff360_gl_post_cash_voucher_dev(req,b,v,mp,'QA approval') THEN RAISE EXCEPTION 'posting replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_gl_post_cash_voucher_dev(gen_random_uuid(),b,v,mp,'QA approval');RAISE EXCEPTION 'duplicate posting accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_voucher_posting_review WHERE voucher_id=v AND posting_status='posted_development') OR (SELECT sum(debit) FROM ff_private.ff360_gl_lines WHERE entry_id=entry)<>100 OR ff_private.ff360_cashbox_available_cash(sh)<>200 THEN RAISE EXCEPTION 'source mismatch';END IF;
 SET CONSTRAINTS ALL DEFERRED;
 PERFORM ff_private.ff360_gl_reverse_dev(gen_random_uuid(),b,entry,dt,'QA correction','QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_voucher_posting_review WHERE voucher_id=v AND posting_status='reversed_accounting_review_cash_unchanged') OR ff_private.ff360_cashbox_available_cash(sh)<>200 OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_movement_by_account WHERE branch_id=b AND net_movements<>0) THEN RAISE EXCEPTION 'accounting reversal altered physical cash';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback voucher posting QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts) OR EXISTS(SELECT 1 FROM ff_private.ff360_voucher_gl_maps) OR EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_vouchers) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;