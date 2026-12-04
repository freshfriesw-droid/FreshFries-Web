-- F8: development-only electronic supplier payment evidence, atomic existing GL posting.
-- No funds transfer, cashbox posting, actual account mapping or commercial activation.
BEGIN;
CREATE TABLE ff_private.ff360_supplier_funding_maps(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),branch_id uuid NOT NULL REFERENCES public.ff_branches(id),method text NOT NULL CHECK(method IN ('bank','wallet')),
 funding_account_id uuid NOT NULL REFERENCES ff_private.ff360_gl_accounts(id),approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 active boolean NOT NULL DEFAULT true,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),environment text NOT NULL DEFAULT 'development' CHECK(environment='development'));
CREATE TABLE ff_private.ff360_supplier_payment_evidence(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),request_id uuid NOT NULL UNIQUE,request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 purchase_match_id uuid NOT NULL REFERENCES ff_private.ff360_purchase_invoice_matches(id),purchase_journal_id uuid NOT NULL REFERENCES ff_private.ff360_gl_entries(id),
 branch_id uuid NOT NULL REFERENCES public.ff_branches(id),business_date date NOT NULL,funding_map_id uuid NOT NULL REFERENCES ff_private.ff360_supplier_funding_maps(id),
 payable_account_id uuid NOT NULL REFERENCES ff_private.ff360_gl_accounts(id),funding_account_id uuid NOT NULL REFERENCES ff_private.ff360_gl_accounts(id),
 method text NOT NULL CHECK(method IN ('bank','wallet')),external_ref text NOT NULL CHECK(external_ref=btrim(external_ref) AND length(external_ref) BETWEEN 1 AND 160),
 amount numeric(18,2) NOT NULL CHECK(amount>0 AND amount::text NOT IN ('NaN','Infinity','-Infinity')),evidence_ref text NOT NULL CHECK(length(btrim(evidence_ref)) BETWEEN 5 AND 300),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),created_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development'),UNIQUE(method,external_ref),CHECK(payable_account_id<>funding_account_id));
ALTER TABLE ff_private.ff360_supplier_funding_maps ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_supplier_payment_evidence ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_supplier_funding_maps,ff_private.ff360_supplier_payment_evidence FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_supplier_funding_map_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'funding mapping history immutable' USING ERRCODE='55000';END IF;
 IF TG_OP='UPDATE' AND (to_jsonb(OLD)-'active') IS DISTINCT FROM (to_jsonb(NEW)-'active') THEN RAISE EXCEPTION 'new funding mapping version required' USING ERRCODE='55000';END IF;
 IF NOT ff_private.ff360_is_operating_branch(NEW.branch_id) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts WHERE id=NEW.funding_account_id AND active AND account_class='asset') THEN RAISE EXCEPTION 'invalid supplier funding account' USING ERRCODE='22023';END IF;RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_supplier_funding_map_guard BEFORE INSERT OR UPDATE OR DELETE ON ff_private.ff360_supplier_funding_maps FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_supplier_funding_map_guard();
CREATE TRIGGER ff360_supplier_payment_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_supplier_payment_evidence FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
ALTER TABLE ff_private.ff360_gl_entries ADD COLUMN source_supplier_payment_id uuid UNIQUE REFERENCES ff_private.ff360_supplier_payment_evidence(id);
ALTER TABLE ff_private.ff360_gl_entries DROP CONSTRAINT ff360_gl_entries_source_kind_check,DROP CONSTRAINT ff360_gl_entries_source_integrity_check,
 ADD CONSTRAINT ff360_gl_entries_source_kind_check CHECK(source_kind IN ('invoice','collection','refund','manual','reversal','purchase_match','supplier_payment')),
 ADD CONSTRAINT ff360_gl_entries_source_integrity_check CHECK((source_supplier_payment_id IS NULL AND ((((source_purchase_match_id IS NULL) AND (source_purchase_map_id IS NULL) AND (((source_kind = 'invoice'::text) AND (source_invoice_id IS NOT NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL)) OR ((source_kind = 'collection'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NOT NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL)) OR ((source_kind = 'refund'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NOT NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL)) OR ((source_kind = 'manual'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NOT NULL) AND ((length(btrim(manual_ref)) >= 1) AND (length(btrim(manual_ref)) <= 160)) AND (reversal_of IS NULL)) OR ((source_kind = 'reversal'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NOT NULL)))) OR ((source_kind = 'purchase_match'::text) AND (source_purchase_match_id IS NOT NULL) AND (source_purchase_map_id IS NOT NULL) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL))))) OR (source_kind='supplier_payment' AND source_supplier_payment_id IS NOT NULL AND source_purchase_match_id IS NULL AND source_purchase_map_id IS NULL AND source_invoice_id IS NULL AND source_collection_id IS NULL AND source_refund_id IS NULL AND manual_ref IS NULL AND reversal_of IS NULL));
CREATE FUNCTION ff_private.ff360_supplier_paid_amount(p_purchase_journal uuid) RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $fn$
 SELECT coalesce(sum(p.amount),0) FROM ff_private.ff360_supplier_payment_evidence p JOIN ff_private.ff360_gl_entries e ON e.source_supplier_payment_id=p.id AND e.sealed WHERE p.purchase_journal_id=p_purchase_journal AND NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries rev WHERE rev.reversal_of=e.id AND rev.sealed);
$fn$;
CREATE FUNCTION ff_private.ff360_validate_supplier_payment_event(p_payment uuid) RETURNS void LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE p ff_private.ff360_supplier_payment_evidence%ROWTYPE;i ff_private.ff360_purchase_invoice_matches%ROWTYPE;j ff_private.ff360_gl_entries%ROWTYPE;g ff_private.ff360_purchase_gl_maps%ROWTYPE;f ff_private.ff360_supplier_funding_maps%ROWTYPE;e ff_private.ff360_gl_entries%ROWTYPE;
BEGIN
 SELECT * INTO STRICT p FROM ff_private.ff360_supplier_payment_evidence WHERE id=p_payment;
 SELECT * INTO STRICT i FROM ff_private.ff360_purchase_invoice_matches WHERE id=p.purchase_match_id;
 SELECT * INTO STRICT j FROM ff_private.ff360_gl_entries WHERE id=p.purchase_journal_id;
 SELECT * INTO STRICT g FROM ff_private.ff360_purchase_gl_maps WHERE id=j.source_purchase_map_id;
 SELECT * INTO STRICT f FROM ff_private.ff360_supplier_funding_maps WHERE id=p.funding_map_id;
 SELECT * INTO e FROM ff_private.ff360_gl_entries WHERE source_supplier_payment_id=p.id AND sealed;
 IF NOT FOUND OR e.request_id IS DISTINCT FROM p.request_id OR e.request_hash IS DISTINCT FROM p.request_hash OR e.created_by IS DISTINCT FROM p.created_by OR e.approval_ref IS DISTINCT FROM p.approval_ref
 OR NOT i.sealed OR NOT j.sealed OR j.source_purchase_match_id IS DISTINCT FROM i.id OR j.branch_id IS DISTINCT FROM p.branch_id OR i.branch_id IS DISTINCT FROM p.branch_id OR p.business_date<j.business_date
 OR g.payable_account_id IS DISTINCT FROM p.payable_account_id OR g.branch_id IS DISTINCT FROM p.branch_id OR f.branch_id IS DISTINCT FROM p.branch_id OR f.method IS DISTINCT FROM p.method OR f.funding_account_id IS DISTINCT FROM p.funding_account_id
 OR ff_private.ff360_supplier_paid_amount(j.id)>i.invoice_total
 OR (EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries WHERE reversal_of=j.id AND sealed) AND NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries WHERE reversal_of=e.id AND sealed))
 THEN RAISE EXCEPTION 'supplier payment source, account or outstanding mismatch' USING ERRCODE='23514';END IF;
END $fn$;
CREATE FUNCTION ff_private.ff360_supplier_payment_source_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN PERFORM ff_private.ff360_validate_supplier_payment_event(NEW.id);RETURN NULL;END $fn$;
CREATE CONSTRAINT TRIGGER ff360_supplier_payment_source_guard AFTER INSERT ON ff_private.ff360_supplier_payment_evidence DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_supplier_payment_source_guard();
CREATE FUNCTION ff_private.ff360_supplier_payment_serialize() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN PERFORM 1 FROM ff_private.ff360_gl_entries WHERE id=NEW.purchase_journal_id FOR UPDATE;IF NOT FOUND THEN RAISE EXCEPTION 'purchase journal unavailable' USING ERRCODE='23503';END IF;RETURN NEW;END $fn$;
CREATE TRIGGER ff360_supplier_payment_serialize BEFORE INSERT ON ff_private.ff360_supplier_payment_evidence FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_supplier_payment_serialize();
CREATE OR REPLACE FUNCTION ff_private.ff360_gl_validate_balance()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE entry_key uuid; e ff_private.ff360_gl_entries%ROWTYPE; n int; dr numeric;cr numeric; source_total numeric; source_branch uuid; source_date date; original ff_private.ff360_gl_entries%ROWTYPE; purchase_map ff_private.ff360_purchase_gl_maps%ROWTYPE; payment ff_private.ff360_supplier_payment_evidence%ROWTYPE;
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
 ELSIF e.source_kind='reversal' THEN
  SELECT * INTO original FROM ff_private.ff360_gl_entries WHERE id=e.reversal_of;
  IF original.source_kind='purchase_match' AND ff_private.ff360_supplier_paid_amount(original.id)>0 THEN RAISE EXCEPTION 'reverse active supplier payments first' USING ERRCODE='23514';END IF;
  IF original.sealed IS DISTINCT FROM true OR original.source_kind='reversal' OR original.branch_id IS DISTINCT FROM e.branch_id OR original.business_date>e.business_date OR (SELECT count(*) FROM ff_private.ff360_gl_lines WHERE entry_id=original.id)<>n OR EXISTS(
  SELECT 1 FROM ff_private.ff360_gl_lines a LEFT JOIN ff_private.ff360_gl_lines b ON b.entry_id=e.id AND b.line_no=a.line_no WHERE a.entry_id=original.id AND (b.id IS NULL OR ROW(a.account_id,a.account_code_snapshot,a.account_name_snapshot,a.debit,a.credit) IS DISTINCT FROM ROW(b.account_id,b.account_code_snapshot,b.account_name_snapshot,b.credit,b.debit))) THEN RAISE EXCEPTION 'reversal is not an exact inverse' USING ERRCODE='23514';END IF;
 END IF;
 IF e.source_kind IN ('invoice','collection','refund','purchase_match','supplier_payment') AND (source_total IS DISTINCT FROM dr OR source_branch IS DISTINCT FROM e.branch_id OR source_date IS DISTINCT FROM e.business_date) THEN RAISE EXCEPTION 'journal does not match source event' USING ERRCODE='23514';END IF;
 RETURN NULL;
END $function$
;
CREATE OR REPLACE FUNCTION ff_private.ff360_gl_reverse_dev(p_request uuid, p_branch uuid, p_entry uuid, p_day date, p_reason text, p_approval text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE e ff_private.ff360_gl_entries%ROWTYPE;old ff_private.ff360_gl_entries%ROWTYPE;entry_key uuid;digest text;reason_value text:=btrim(p_reason);approval_value text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 IF p_request IS NULL OR p_entry IS NULL OR p_day IS NULL OR p_day>public.ff_business_date(now()) OR coalesce(length(reason_value),0) NOT BETWEEN 5 AND 500 OR coalesce(length(approval_value),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'reversal reason, date and approval required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'entry',p_entry,'day',p_day,'reason',reason_value,'approval',approval_value)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-gl:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_gl_entries WHERE request_id=p_request;
 IF FOUND THEN
  IF old.created_by IS DISTINCT FROM auth.uid() OR old.request_hash IS DISTINCT FROM digest OR NOT old.sealed THEN RAISE EXCEPTION 'reversal request conflict' USING ERRCODE='23505';END IF;
  RETURN old.id;
 END IF;
 SELECT * INTO e FROM ff_private.ff360_gl_entries WHERE id=p_entry AND branch_id=p_branch AND sealed FOR UPDATE;
 IF NOT FOUND OR e.source_kind='reversal' OR p_day<e.business_date THEN RAISE EXCEPTION 'reversal source not eligible' USING ERRCODE='22023';END IF;
 IF e.source_kind='purchase_match' AND ff_private.ff360_supplier_paid_amount(e.id)>0 THEN RAISE EXCEPTION 'reverse active supplier payments first' USING ERRCODE='55000';END IF;
 INSERT INTO ff_private.ff360_gl_entries(request_id,branch_id,business_date,created_by,description,approval_ref,source_kind,reversal_of,request_hash)
 VALUES(p_request,p_branch,p_day,auth.uid(),reason_value,approval_value,'reversal',e.id,digest) RETURNING id INTO entry_key;
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit)
 SELECT entry_key,line_no,account_id,account_code_snapshot,account_name_snapshot,credit,debit FROM ff_private.ff360_gl_lines WHERE entry_id=e.id ORDER BY line_no;
 UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=entry_key;
 RETURN entry_key;
END $function$
;
CREATE FUNCTION ff_private.ff360_record_supplier_payment_dev(p_request uuid,p_branch uuid,p_purchase_journal uuid,p_funding_map uuid,p_day date,p_amount numeric,p_ref text,p_evidence text,p_approval text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE j ff_private.ff360_gl_entries%ROWTYPE;old ff_private.ff360_gl_entries%ROWTYPE;i ff_private.ff360_purchase_invoice_matches%ROWTYPE;g ff_private.ff360_purchase_gl_maps%ROWTYPE;f ff_private.ff360_supplier_funding_maps%ROWTYPE;ap ff_private.ff360_gl_accounts%ROWTYPE;fund ff_private.ff360_gl_accounts%ROWTYPE;payment_key uuid;key_id uuid;digest text;ref text:=btrim(p_ref);evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 IF p_request IS NULL OR p_branch IS NULL OR p_purchase_journal IS NULL OR p_funding_map IS NULL OR p_day IS NULL OR p_day>public.ff_business_date(now()) OR p_amount IS NULL OR p_amount::text IN ('NaN','Infinity','-Infinity') OR p_amount<=0 OR p_amount<>round(p_amount,2) OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit payment evidence required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'journal',p_purchase_journal,'funding_map',p_funding_map,'day',p_day,'amount',p_amount,'ref',ref,'evidence',evidence,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-gl:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_gl_entries WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.created_by IS DISTINCT FROM auth.uid() OR old.source_kind<>'supplier_payment' OR NOT old.sealed THEN RAISE EXCEPTION 'supplier payment replay conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 SELECT * INTO j FROM ff_private.ff360_gl_entries WHERE id=p_purchase_journal AND branch_id=p_branch AND source_kind='purchase_match' AND sealed FOR UPDATE;
 IF NOT FOUND OR p_day<j.business_date OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries WHERE reversal_of=j.id AND sealed) THEN RAISE EXCEPTION 'active purchase journal required' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT i FROM ff_private.ff360_purchase_invoice_matches WHERE id=j.source_purchase_match_id AND sealed;
 IF ff_private.ff360_supplier_paid_amount(j.id)+p_amount>i.invoice_total THEN RAISE EXCEPTION 'payment exceeds outstanding supplier invoice' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT g FROM ff_private.ff360_purchase_gl_maps WHERE id=j.source_purchase_map_id;
 SELECT * INTO f FROM ff_private.ff360_supplier_funding_maps WHERE id=p_funding_map AND branch_id=p_branch AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'approved funding mapping required' USING ERRCODE='22023';END IF;
 SELECT * INTO ap FROM ff_private.ff360_gl_accounts WHERE id=g.payable_account_id AND active AND account_class='liability' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'payable account unavailable' USING ERRCODE='22023';END IF;
 SELECT * INTO fund FROM ff_private.ff360_gl_accounts WHERE id=f.funding_account_id AND active AND account_class='asset' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'funding account unavailable' USING ERRCODE='22023';END IF;
 INSERT INTO ff_private.ff360_supplier_payment_evidence(request_id,request_hash,purchase_match_id,purchase_journal_id,branch_id,business_date,funding_map_id,payable_account_id,funding_account_id,method,external_ref,amount,evidence_ref,approval_ref,created_by)
 VALUES(p_request,digest,i.id,j.id,p_branch,p_day,f.id,ap.id,fund.id,f.method,ref,p_amount,evidence,approval,auth.uid()) RETURNING id INTO payment_key;
 INSERT INTO ff_private.ff360_gl_entries(request_id,branch_id,business_date,created_by,description,approval_ref,source_kind,source_supplier_payment_id,request_hash)
 VALUES(p_request,p_branch,p_day,auth.uid(),'Recorded supplier electronic payment evidence - development only',approval,'supplier_payment',payment_key,digest) RETURNING id INTO key_id;
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit)
 VALUES(key_id,1,ap.id,ap.code,ap.name,p_amount,0),(key_id,2,fund.id,fund.code,fund.name,0,p_amount);
 UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=key_id;RETURN key_id;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_supplier_funding_map_guard(),ff_private.ff360_supplier_paid_amount(uuid),ff_private.ff360_validate_supplier_payment_event(uuid),ff_private.ff360_supplier_payment_source_guard(),ff_private.ff360_supplier_payment_serialize(),ff_private.ff360_record_supplier_payment_dev(uuid,uuid,uuid,uuid,date,numeric,text,text,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE VIEW ff_private.ff360_supplier_invoice_development_settlement WITH(security_invoker=true,security_barrier=true) AS
SELECT s.match_id,s.supplier_id,s.branch_id,s.invoice_date,s.posting_status,s.journal_id,
 CASE WHEN s.posting_status='posted_development' THEN s.invoice_total ELSE NULL END recognized_amount,
 CASE WHEN s.posting_status='posted_development' THEN ff_private.ff360_supplier_paid_amount(s.journal_id) ELSE NULL END evidenced_payment,
 CASE WHEN s.posting_status='posted_development' THEN s.invoice_total-ff_private.ff360_supplier_paid_amount(s.journal_id) ELSE NULL END outstanding_from_development_events
FROM ff_private.ff360_supplier_invoice_posting_status s;
REVOKE ALL ON ff_private.ff360_supplier_invoice_development_settlement FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;sup uuid:=gen_random_uuid();mat uuid;wh uuid;po uuid;ln uuid;r1 uuid;match_key uuid;debit_key uuid;credit_key uuid;fund_key uuid;map_key uuid;fund_map uuid;entry_key uuid;pay1 uuid;pay2 uuid;req uuid:=gen_random_uuid();dt date:=public.ff_business_date(now());ls jsonb;
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active;
 IF m IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 UPDATE ff_private.ff360_financial_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 UPDATE ff_private.ff360_gl_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_purchase_supplier_refs(supplier_id,knowledge_source,knowledge_record_ref,verified,verification_ref) VALUES(sup,'Fresh Fries Knowledge Hub','QA only',true,'QA evidence');
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES('QA-SETTLE','QA material','raw','kg','QA approval') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-SETTLE','QA warehouse','branch',b,'QA approval') RETURNING id INTO wh;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b,'opening',mat,NULL,wh,0,'QA-SETTLE-OPEN','QA opening','QA approval');
 ls:=jsonb_build_array(jsonb_build_object('material_id',mat,'unit','kg','qty',3,'unit_price',100));
 po:=ff_private.ff360_purchase_order_dev(gen_random_uuid(),b,sup,wh,'QA-SETTLE-PO','QA approval',ls);
 SELECT id INTO STRICT ln FROM ff_private.ff360_purchase_order_lines WHERE order_id=po;
 r1:=ff_private.ff360_purchase_receive_dev(gen_random_uuid(),b,ln,3,'QA-SETTLE-R1','QA evidence','QA approval');
 match_key:=ff_private.ff360_purchase_match_invoice_dev(gen_random_uuid(),b,sup,'QA-SETTLE-INV',dt,300,'QA document','QA approval',ARRAY[r1]);
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-SETTLE-ASSET','QA inventory','asset','QA only') RETURNING id INTO debit_key;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-SETTLE-AP','QA payable','liability','QA only') RETURNING id INTO credit_key;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-SETTLE-BANK','QA bank','asset','QA only') RETURNING id INTO fund_key;
 INSERT INTO ff_private.ff360_purchase_gl_maps(branch_id,debit_account_id,payable_account_id,approval_ref) VALUES(b,debit_key,credit_key,'QA mapping') RETURNING id INTO map_key;
 INSERT INTO ff_private.ff360_supplier_funding_maps(branch_id,method,funding_account_id,approval_ref) VALUES(b,'bank',fund_key,'QA mapping') RETURNING id INTO fund_map;
 entry_key:=ff_private.ff360_gl_post_purchase_match_dev(gen_random_uuid(),b,match_key,map_key,'QA approval');
 pay1:=ff_private.ff360_record_supplier_payment_dev(req,b,entry_key,fund_map,dt,100,'QA-PAY-1','QA evidence','QA approval');
 IF pay1 IS DISTINCT FROM ff_private.ff360_record_supplier_payment_dev(req,b,entry_key,fund_map,dt,100,'QA-PAY-1','QA evidence','QA approval') THEN RAISE EXCEPTION 'payment replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_record_supplier_payment_dev(gen_random_uuid(),b,entry_key,fund_map,dt,201,'QA-PAY-2','QA evidence','QA approval');RAISE EXCEPTION 'overpayment accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_record_supplier_payment_dev(gen_random_uuid(),b,entry_key,fund_map,dt,50,'QA-PAY-1','QA evidence','QA approval');RAISE EXCEPTION 'duplicate evidence accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_supplier_invoice_development_settlement WHERE match_id=match_key AND evidenced_payment=100 AND outstanding_from_development_events=200) THEN RAISE EXCEPTION 'partial settlement mismatch';END IF;
 SET CONSTRAINTS ALL DEFERRED;
 pay2:=ff_private.ff360_record_supplier_payment_dev(gen_random_uuid(),b,entry_key,fund_map,dt,200,'QA-PAY-2','QA evidence','QA approval');
 BEGIN PERFORM ff_private.ff360_gl_reverse_dev(gen_random_uuid(),b,entry_key,dt,'QA invalid reversal','QA approval');RAISE EXCEPTION 'invoice with active payment reversed';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_supplier_invoice_development_settlement WHERE match_id=match_key AND evidenced_payment=300 AND outstanding_from_development_events=0) OR (SELECT sum(net_movements) FROM ff_private.ff360_gl_movement_by_account WHERE branch_id=b AND account_id=credit_key)<>0 THEN RAISE EXCEPTION 'full settlement mismatch';END IF;
 SET CONSTRAINTS ALL DEFERRED;
 PERFORM ff_private.ff360_gl_reverse_dev(gen_random_uuid(),b,pay2,dt,'QA payment reversal','QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_supplier_invoice_development_settlement WHERE match_id=match_key AND evidenced_payment=100 AND outstanding_from_development_events=200) THEN RAISE EXCEPTION 'payment reversal mismatch';END IF;
 SET CONSTRAINTS ALL DEFERRED;
 PERFORM ff_private.ff360_gl_reverse_dev(gen_random_uuid(),b,pay1,dt,'QA payment reversal','QA approval');
 PERFORM ff_private.ff360_gl_reverse_dev(gen_random_uuid(),b,entry_key,dt,'QA invoice reversal','QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_supplier_invoice_development_settlement WHERE match_id=match_key AND posting_status='reversed' AND outstanding_from_development_events IS NULL) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_movement_by_account WHERE branch_id=b AND net_movements<>0) THEN RAISE EXCEPTION 'all reversals mismatch';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback supplier settlement QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts) OR EXISTS(SELECT 1 FROM ff_private.ff360_supplier_funding_maps) OR EXISTS(SELECT 1 FROM ff_private.ff360_supplier_payment_evidence) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_invoice_matches) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;