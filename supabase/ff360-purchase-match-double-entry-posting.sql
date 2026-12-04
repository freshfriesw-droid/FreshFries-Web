-- F8: branch purchase match -> existing double entry, no separate payable ledger.
-- Explicit approved mapping, development gates only. Central cost-center policy and settlement remain open.
BEGIN;
CREATE TABLE ff_private.ff360_purchase_gl_maps(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 debit_account_id uuid NOT NULL REFERENCES ff_private.ff360_gl_accounts(id),
 payable_account_id uuid NOT NULL REFERENCES ff_private.ff360_gl_accounts(id),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 active boolean NOT NULL DEFAULT true,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK(debit_account_id<>payable_account_id),environment text NOT NULL DEFAULT 'development' CHECK(environment='development'));
ALTER TABLE ff_private.ff360_purchase_gl_maps ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_purchase_gl_maps FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_purchase_gl_map_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'account mapping history immutable' USING ERRCODE='55000';END IF;
 IF TG_OP='UPDATE' AND (to_jsonb(OLD)-'active') IS DISTINCT FROM (to_jsonb(NEW)-'active') THEN RAISE EXCEPTION 'new mapping version required' USING ERRCODE='55000';END IF;
 IF NOT ff_private.ff360_is_operating_branch(NEW.branch_id) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts WHERE id=NEW.debit_account_id AND active AND account_class IN ('asset','expense')) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts WHERE id=NEW.payable_account_id AND active AND account_class='liability') THEN RAISE EXCEPTION 'invalid purchase account classes or branch' USING ERRCODE='22023';END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_purchase_gl_mapping_guard BEFORE INSERT OR UPDATE OR DELETE ON ff_private.ff360_purchase_gl_maps FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_purchase_gl_map_guard();
ALTER TABLE ff_private.ff360_gl_entries ADD COLUMN source_purchase_match_id uuid UNIQUE REFERENCES ff_private.ff360_purchase_invoice_matches(id), ADD COLUMN source_purchase_map_id uuid REFERENCES ff_private.ff360_purchase_gl_maps(id);
ALTER TABLE ff_private.ff360_gl_entries DROP CONSTRAINT ff360_gl_entries_source_kind_check,DROP CONSTRAINT ff360_gl_entries_check,
 ADD CONSTRAINT ff360_gl_entries_source_kind_check CHECK(source_kind IN ('invoice','collection','refund','manual','reversal','purchase_match')),
 ADD CONSTRAINT ff360_gl_entries_source_integrity_check CHECK((source_purchase_match_id IS NULL AND source_purchase_map_id IS NULL AND ((((source_kind = 'invoice'::text) AND (source_invoice_id IS NOT NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL)) OR ((source_kind = 'collection'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NOT NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL)) OR ((source_kind = 'refund'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NOT NULL) AND (manual_ref IS NULL) AND (reversal_of IS NULL)) OR ((source_kind = 'manual'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NOT NULL) AND ((length(btrim(manual_ref)) >= 1) AND (length(btrim(manual_ref)) <= 160)) AND (reversal_of IS NULL)) OR ((source_kind = 'reversal'::text) AND (source_invoice_id IS NULL) AND (source_collection_id IS NULL) AND (source_refund_id IS NULL) AND (manual_ref IS NULL) AND (reversal_of IS NOT NULL))))) OR (source_kind='purchase_match' AND source_purchase_match_id IS NOT NULL AND source_purchase_map_id IS NOT NULL AND source_invoice_id IS NULL AND source_collection_id IS NULL AND source_refund_id IS NULL AND manual_ref IS NULL AND reversal_of IS NULL));
CREATE OR REPLACE FUNCTION ff_private.ff360_gl_validate_balance()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE entry_key uuid; e ff_private.ff360_gl_entries%ROWTYPE; n int; dr numeric;cr numeric; source_total numeric; source_branch uuid; source_date date; original ff_private.ff360_gl_entries%ROWTYPE; purchase_map ff_private.ff360_purchase_gl_maps%ROWTYPE;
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
 ELSIF e.source_kind='reversal' THEN
  SELECT * INTO original FROM ff_private.ff360_gl_entries WHERE id=e.reversal_of;
  IF original.sealed IS DISTINCT FROM true OR original.source_kind='reversal' OR original.branch_id IS DISTINCT FROM e.branch_id OR original.business_date>e.business_date OR (SELECT count(*) FROM ff_private.ff360_gl_lines WHERE entry_id=original.id)<>n OR EXISTS(
  SELECT 1 FROM ff_private.ff360_gl_lines a LEFT JOIN ff_private.ff360_gl_lines b ON b.entry_id=e.id AND b.line_no=a.line_no WHERE a.entry_id=original.id AND (b.id IS NULL OR ROW(a.account_id,a.account_code_snapshot,a.account_name_snapshot,a.debit,a.credit) IS DISTINCT FROM ROW(b.account_id,b.account_code_snapshot,b.account_name_snapshot,b.credit,b.debit))) THEN RAISE EXCEPTION 'reversal is not an exact inverse' USING ERRCODE='23514';END IF;
 END IF;
 IF e.source_kind IN ('invoice','collection','refund','purchase_match') AND (source_total IS DISTINCT FROM dr OR source_branch IS DISTINCT FROM e.branch_id OR source_date IS DISTINCT FROM e.business_date) THEN RAISE EXCEPTION 'journal does not match source event' USING ERRCODE='23514';END IF;
 RETURN NULL;
END $function$
;
CREATE FUNCTION ff_private.ff360_gl_post_purchase_match_dev(p_request uuid,p_branch uuid,p_match uuid,p_map uuid,p_approval text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE old ff_private.ff360_gl_entries%ROWTYPE;i ff_private.ff360_purchase_invoice_matches%ROWTYPE;m ff_private.ff360_purchase_gl_maps%ROWTYPE;d ff_private.ff360_gl_accounts%ROWTYPE;c ff_private.ff360_gl_accounts%ROWTYPE;digest text;key_id uuid;approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_gl_dev_guard(p_branch);
 IF p_request IS NULL OR p_branch IS NULL OR p_match IS NULL OR p_map IS NULL OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit branch, match, account mapping and approval required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'match',p_match,'map',p_map,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-gl:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_gl_entries WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.created_by IS DISTINCT FROM auth.uid() OR old.source_kind<>'purchase_match' OR NOT old.sealed THEN RAISE EXCEPTION 'purchase journal replay conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 SELECT * INTO i FROM ff_private.ff360_purchase_invoice_matches WHERE id=p_match AND sealed AND branch_id=p_branch FOR SHARE;
 IF NOT FOUND OR i.invoice_date>public.ff_business_date(now()) THEN RAISE EXCEPTION 'matched branch invoice not eligible' USING ERRCODE='22023';END IF;
 SELECT * INTO m FROM ff_private.ff360_purchase_gl_maps WHERE id=p_map AND branch_id=p_branch AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'approved branch account mapping required' USING ERRCODE='22023';END IF;
 SELECT * INTO d FROM ff_private.ff360_gl_accounts WHERE id=m.debit_account_id AND active AND account_class IN ('asset','expense') FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'purchase debit account unavailable' USING ERRCODE='22023';END IF;
 SELECT * INTO c FROM ff_private.ff360_gl_accounts WHERE id=m.payable_account_id AND active AND account_class='liability' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'payable account unavailable' USING ERRCODE='22023';END IF;
 INSERT INTO ff_private.ff360_gl_entries(request_id,branch_id,business_date,created_by,description,approval_ref,source_kind,source_purchase_match_id,source_purchase_map_id,request_hash)
 VALUES(p_request,p_branch,i.invoice_date,auth.uid(),'Matched supplier invoice - development only',approval,'purchase_match',i.id,m.id,digest) RETURNING id INTO key_id;
 INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit)
 VALUES(key_id,1,d.id,d.code,d.name,i.invoice_total,0),(key_id,2,c.id,c.code,c.name,0,i.invoice_total);
 UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=key_id;
 RETURN key_id;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_purchase_gl_map_guard(),ff_private.ff360_gl_post_purchase_match_dev(uuid,uuid,uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE VIEW ff_private.ff360_supplier_invoice_posting_status WITH(security_invoker=true,security_barrier=true) AS
SELECT i.id match_id,i.supplier_id,i.branch_id,i.invoice_date,i.invoice_total,e.id journal_id,r.id reversal_id,
 CASE WHEN r.id IS NOT NULL THEN 'reversed' WHEN e.id IS NOT NULL THEN 'posted_development' ELSE 'unposted' END posting_status
FROM ff_private.ff360_purchase_invoice_matches i LEFT JOIN ff_private.ff360_gl_entries e ON e.source_purchase_match_id=i.id AND e.sealed LEFT JOIN ff_private.ff360_gl_entries r ON r.reversal_of=e.id AND r.sealed WHERE i.sealed;
REVOKE ALL ON ff_private.ff360_supplier_invoice_posting_status FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;b2 uuid;sup uuid:=gen_random_uuid();mat uuid;wh uuid;po uuid;ln uuid;r1 uuid;match_key uuid;debit_key uuid;credit_key uuid;map_key uuid;entry_key uuid;rev_key uuid;req uuid:=gen_random_uuid();dt date:=public.ff_business_date(now());ls jsonb;
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active;SELECT id INTO STRICT b2 FROM public.ff_branches WHERE code='sam_mall' AND active;
 IF m IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 UPDATE ff_private.ff360_financial_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 BEGIN PERFORM ff_private.ff360_gl_post_purchase_match_dev(req,b,gen_random_uuid(),gen_random_uuid(),'QA approval');RAISE EXCEPTION 'disabled GL gate bypassed';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 UPDATE ff_private.ff360_gl_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_purchase_supplier_refs(supplier_id,knowledge_source,knowledge_record_ref,verified,verification_ref) VALUES(sup,'Fresh Fries Knowledge Hub','QA only',true,'QA evidence');
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES('QA-AP','QA material','raw','kg','QA approval') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-AP','QA warehouse','branch',b,'QA approval') RETURNING id INTO wh;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b,'opening',mat,NULL,wh,0,'QA-AP-OPEN','QA opening','QA approval');
 ls:=jsonb_build_array(jsonb_build_object('material_id',mat,'unit','kg','qty',3,'unit_price',100));
 po:=ff_private.ff360_purchase_order_dev(gen_random_uuid(),b,sup,wh,'QA-AP-PO','QA approval',ls);
 SELECT id INTO STRICT ln FROM ff_private.ff360_purchase_order_lines WHERE order_id=po;
 r1:=ff_private.ff360_purchase_receive_dev(gen_random_uuid(),b,ln,3,'QA-AP-R1','QA evidence','QA approval');
 match_key:=ff_private.ff360_purchase_match_invoice_dev(gen_random_uuid(),b,sup,'QA-AP-INV',dt,300,'QA document','QA approval',ARRAY[r1]);
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-INVENTORY','QA inventory','asset','QA only') RETURNING id INTO debit_key;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-PAYABLE','QA supplier payable','liability','QA only') RETURNING id INTO credit_key;
 BEGIN INSERT INTO ff_private.ff360_purchase_gl_maps(branch_id,debit_account_id,payable_account_id,approval_ref) VALUES(b,credit_key,debit_key,'QA wrong classes');RAISE EXCEPTION 'wrong class accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 INSERT INTO ff_private.ff360_purchase_gl_maps(branch_id,debit_account_id,payable_account_id,approval_ref) VALUES(b,debit_key,credit_key,'QA explicit mapping') RETURNING id INTO map_key;
 BEGIN PERFORM ff_private.ff360_gl_post_purchase_match_dev(req,b2,match_key,map_key,'QA approval');RAISE EXCEPTION 'wrong branch accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 entry_key:=ff_private.ff360_gl_post_purchase_match_dev(req,b,match_key,map_key,'QA approval');
 IF entry_key IS DISTINCT FROM ff_private.ff360_gl_post_purchase_match_dev(req,b,match_key,map_key,'QA approval') THEN RAISE EXCEPTION 'posting replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_gl_post_purchase_match_dev(gen_random_uuid(),b,match_key,map_key,'QA approval');RAISE EXCEPTION 'duplicate payable posting accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_supplier_invoice_posting_status WHERE match_id=match_key AND posting_status='posted_development') OR (SELECT sum(debit) FROM ff_private.ff360_gl_lines WHERE entry_id=entry_key)<>300 OR (SELECT sum(credit) FROM ff_private.ff360_gl_lines WHERE entry_id=entry_key)<>300 OR (SELECT quantity FROM ff_private.ff360_inventory_balances WHERE warehouse_id=wh AND material_id=mat)<>3 THEN RAISE EXCEPTION 'posting source totals mismatch';END IF;
 SET CONSTRAINTS ALL DEFERRED;
 rev_key:=ff_private.ff360_gl_reverse_dev(gen_random_uuid(),b,entry_key,dt,'QA documented reversal','QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_supplier_invoice_posting_status WHERE match_id=match_key AND posting_status='reversed' AND reversal_id=rev_key) OR (SELECT sum(net_movements) FROM ff_private.ff360_gl_movement_by_account WHERE branch_id=b AND account_id=credit_key)<>0 THEN RAISE EXCEPTION 'payable reversal mismatch';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback payable posting QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_gl_maps) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_invoice_matches) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;