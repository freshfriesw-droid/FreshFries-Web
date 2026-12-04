-- F8 decision 41: exact supplier invoice/receipt match, not AP posting.
-- One whole receipt belongs to one invoice in this development path. Variances require review.
BEGIN;
CREATE TABLE ff_private.ff360_purchase_invoice_matches(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),request_id uuid NOT NULL UNIQUE,
 request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 supplier_id uuid NOT NULL REFERENCES ff_private.ff360_purchase_supplier_refs(supplier_id),
 branch_id uuid REFERENCES public.ff_branches(id),
 invoice_reference text NOT NULL CHECK(invoice_reference=btrim(invoice_reference) AND length(invoice_reference) BETWEEN 1 AND 160),
 invoice_date date NOT NULL,invoice_total numeric(18,2) NOT NULL CHECK(invoice_total>0 AND invoice_total::text NOT IN ('NaN','Infinity','-Infinity')),
 evidence_ref text NOT NULL CHECK(length(btrim(evidence_ref)) BETWEEN 5 AND 300),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 reviewed_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 reviewed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 sealed boolean NOT NULL DEFAULT false,
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development'),
 UNIQUE(supplier_id,invoice_reference));
CREATE TABLE ff_private.ff360_purchase_invoice_match_lines(
 match_id uuid NOT NULL REFERENCES ff_private.ff360_purchase_invoice_matches(id),
 receipt_id uuid NOT NULL UNIQUE REFERENCES ff_private.ff360_purchase_receipts(id),
 expected_amount numeric(18,2) NOT NULL CHECK(expected_amount>=0 AND expected_amount::text NOT IN ('NaN','Infinity','-Infinity')),
 PRIMARY KEY(match_id,receipt_id));
ALTER TABLE ff_private.ff360_purchase_invoice_matches ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_purchase_invoice_match_lines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_purchase_invoice_matches,ff_private.ff360_purchase_invoice_match_lines FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_purchase_invoice_seal_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF TG_OP='DELETE' OR OLD.sealed OR NOT NEW.sealed OR (to_jsonb(OLD)-'sealed') IS DISTINCT FROM (to_jsonb(NEW)-'sealed') THEN RAISE EXCEPTION 'matched invoice immutable except initial sealing' USING ERRCODE='55000';END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_purchase_invoice_seal BEFORE UPDATE OR DELETE ON ff_private.ff360_purchase_invoice_matches FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_purchase_invoice_seal_guard();
CREATE FUNCTION ff_private.ff360_purchase_invoice_line_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE is_sealed boolean;
BEGIN
 IF TG_OP<>'INSERT' THEN RAISE EXCEPTION 'matched invoice lines immutable' USING ERRCODE='55000';END IF;
 SELECT sealed INTO is_sealed FROM ff_private.ff360_purchase_invoice_matches WHERE id=NEW.match_id FOR UPDATE;
 IF NOT FOUND OR is_sealed THEN RAISE EXCEPTION 'invoice match sealed or missing' USING ERRCODE='55000';END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_purchase_invoice_line_seal BEFORE INSERT OR UPDATE OR DELETE ON ff_private.ff360_purchase_invoice_match_lines FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_purchase_invoice_line_guard();
CREATE FUNCTION ff_private.ff360_purchase_invoice_validate() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE key_id uuid; h ff_private.ff360_purchase_invoice_matches%ROWTYPE; amount numeric; n bigint;
BEGIN
 IF TG_TABLE_NAME='ff360_purchase_invoice_matches' THEN key_id:=NEW.id;ELSE key_id:=NEW.match_id;END IF;
 SELECT * INTO STRICT h FROM ff_private.ff360_purchase_invoice_matches WHERE id=key_id;
 SELECT count(*),sum(x.expected_amount) INTO n,amount FROM ff_private.ff360_purchase_invoice_match_lines x WHERE x.match_id=key_id;
 IF NOT h.sealed OR n NOT BETWEEN 1 AND 100 OR amount IS DISTINCT FROM h.invoice_total OR EXISTS(
 SELECT 1 FROM ff_private.ff360_purchase_invoice_match_lines x
 JOIN ff_private.ff360_purchase_receipts r ON r.id=x.receipt_id JOIN ff_private.ff360_purchase_order_lines l ON l.id=r.order_line_id JOIN ff_private.ff360_purchase_orders o ON o.id=l.order_id
 WHERE x.match_id=key_id AND (o.supplier_id IS DISTINCT FROM h.supplier_id OR o.branch_id IS DISTINCT FROM h.branch_id OR x.expected_amount IS DISTINCT FROM round(r.received_quantity*l.quoted_unit_price,2))) THEN RAISE EXCEPTION 'invoice match inconsistent with authorized receipts' USING ERRCODE='23514';END IF;
 RETURN NULL;
END $fn$;
CREATE CONSTRAINT TRIGGER ff360_purchase_invoice_matched AFTER INSERT ON ff_private.ff360_purchase_invoice_matches DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_purchase_invoice_validate();
CREATE CONSTRAINT TRIGGER ff360_purchase_invoice_lines_matched AFTER INSERT ON ff_private.ff360_purchase_invoice_match_lines DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_purchase_invoice_validate();
CREATE FUNCTION ff_private.ff360_purchase_match_invoice_dev(p_request uuid,p_branch uuid,p_supplier uuid,p_reference text,p_date date,p_total numeric,p_evidence text,p_approval text,p_receipts uuid[])
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE old ff_private.ff360_purchase_invoice_matches%ROWTYPE; ids uuid[];digest text;key_id uuid;cnt bigint;expected numeric;ref text:=btrim(p_reference);evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);rkey uuid;
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 IF p_request IS NULL OR p_supplier IS NULL OR p_date IS NULL OR p_date>(now() at time zone 'Asia/Aden')::date OR p_total IS NULL OR p_total::text IN ('NaN','Infinity','-Infinity') OR p_total<=0 OR p_total<>round(p_total,2) OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 OR coalesce(cardinality(p_receipts),0) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'invoice document and receipt evidence required' USING ERRCODE='22023';END IF;
 SELECT array_agg(DISTINCT x ORDER BY x) INTO ids FROM unnest(p_receipts) t(x) WHERE x IS NOT NULL;
 IF cardinality(ids) IS DISTINCT FROM cardinality(p_receipts) THEN RAISE EXCEPTION 'duplicate or empty receipt reference' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'supplier',p_supplier,'invoice',ref,'date',p_date,'total',p_total,'evidence',evidence,'approval',approval,'receipts',ids)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-purchase-invoice:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_purchase_invoice_matches WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.reviewed_by IS DISTINCT FROM auth.uid() OR NOT old.sealed THEN RAISE EXCEPTION 'invoice match request conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_supplier_refs s WHERE s.supplier_id=p_supplier AND s.verified) THEN RAISE EXCEPTION 'verified supplier required' USING ERRCODE='22023';END IF;
 FOREACH rkey IN ARRAY ids LOOP
  PERFORM 1 FROM ff_private.ff360_purchase_receipts WHERE id=rkey FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'receipt unavailable' USING ERRCODE='22023';END IF;
 END LOOP;
 SELECT count(*),sum(round(r.received_quantity*l.quoted_unit_price,2)) INTO cnt,expected
 FROM ff_private.ff360_purchase_receipts r JOIN ff_private.ff360_purchase_order_lines l ON l.id=r.order_line_id JOIN ff_private.ff360_purchase_orders o ON o.id=l.order_id
 WHERE r.id=ANY(ids) AND o.supplier_id=p_supplier AND o.branch_id IS NOT DISTINCT FROM p_branch;
 IF cnt<>cardinality(ids) OR expected IS DISTINCT FROM p_total THEN RAISE EXCEPTION 'invoice quantity or price variance requires separate review' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_purchase_invoice_match_lines WHERE receipt_id=ANY(ids)) THEN RAISE EXCEPTION 'receipt already matched to invoice' USING ERRCODE='23505';END IF;
 INSERT INTO ff_private.ff360_purchase_invoice_matches(request_id,request_hash,supplier_id,branch_id,invoice_reference,invoice_date,invoice_total,evidence_ref,approval_ref,reviewed_by)
 VALUES(p_request,digest,p_supplier,p_branch,ref,p_date,p_total,evidence,approval,auth.uid()) RETURNING id INTO key_id;
 INSERT INTO ff_private.ff360_purchase_invoice_match_lines(match_id,receipt_id,expected_amount)
 SELECT key_id,r.id,round(r.received_quantity*l.quoted_unit_price,2) FROM ff_private.ff360_purchase_receipts r JOIN ff_private.ff360_purchase_order_lines l ON l.id=r.order_line_id WHERE r.id=ANY(ids);
 UPDATE ff_private.ff360_purchase_invoice_matches SET sealed=true WHERE id=key_id;
 RETURN key_id;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_purchase_invoice_seal_guard(),ff_private.ff360_purchase_invoice_line_guard(),ff_private.ff360_purchase_invoice_validate(),ff_private.ff360_purchase_match_invoice_dev(uuid,uuid,uuid,text,date,numeric,text,text,uuid[]) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;b2 uuid;sup uuid:=gen_random_uuid();mat uuid;wh uuid;po uuid;ln uuid;r1 uuid;r2 uuid;req uuid:=gen_random_uuid();matched uuid;dt date:=(now() at time zone 'Asia/Aden')::date;ls jsonb;
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active;SELECT id INTO STRICT b2 FROM public.ff_branches WHERE code='sam_mall' AND active;
 IF m IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_purchase_supplier_refs(supplier_id,knowledge_source,knowledge_record_ref,verified,verification_ref) VALUES(sup,'Fresh Fries Knowledge Hub','QA only',true,'QA evidence');
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES('QA-INVOICE-MATCH','QA material','raw','kg','QA approval') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-INVOICE-MATCH','QA warehouse','branch',b,'QA approval') RETURNING id INTO wh;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b,'opening',mat,NULL,wh,0,'QA-IM-OPEN','QA explicit opening','QA approval');
 ls:=jsonb_build_array(jsonb_build_object('material_id',mat,'unit','kg','qty',5,'unit_price',100));
 po:=ff_private.ff360_purchase_order_dev(gen_random_uuid(),b,sup,wh,'QA-IM-PO','QA approval',ls);
 SELECT id INTO STRICT ln FROM ff_private.ff360_purchase_order_lines WHERE order_id=po;
 r1:=ff_private.ff360_purchase_receive_dev(gen_random_uuid(),b,ln,2,'QA-IM-R1','QA evidence','QA approval');
 r2:=ff_private.ff360_purchase_receive_dev(gen_random_uuid(),b,ln,3,'QA-IM-R2','QA evidence','QA approval');
 BEGIN PERFORM ff_private.ff360_purchase_match_invoice_dev(req,b,sup,'QA-IM-1',dt,501,'QA document','QA approval',ARRAY[r1,r2]);RAISE EXCEPTION 'price variance accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_purchase_match_invoice_dev(req,b2,sup,'QA-IM-1',dt,500,'QA document','QA approval',ARRAY[r1,r2]);RAISE EXCEPTION 'wrong branch accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_purchase_match_invoice_dev(req,b,sup,'QA-IM-1',dt,400,'QA document','QA approval',ARRAY[r1,r1]);RAISE EXCEPTION 'duplicate receipt input accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 matched:=ff_private.ff360_purchase_match_invoice_dev(req,b,sup,'QA-IM-1',dt,500,'QA document','QA approval',ARRAY[r1,r2]);
 IF matched IS DISTINCT FROM ff_private.ff360_purchase_match_invoice_dev(req,b,sup,'QA-IM-1',dt,500,'QA document','QA approval',ARRAY[r2,r1]) THEN RAISE EXCEPTION 'replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_purchase_match_invoice_dev(gen_random_uuid(),b,sup,'QA-IM-2',dt,200,'QA document','QA approval',ARRAY[r1]);RAISE EXCEPTION 'receipt duplicated';EXCEPTION WHEN unique_violation THEN NULL;END;
 BEGIN UPDATE ff_private.ff360_purchase_invoice_matches SET invoice_total=501 WHERE id=matched;RAISE EXCEPTION 'matched invoice mutable';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 SET CONSTRAINTS ALL IMMEDIATE;
 IF (SELECT sum(expected_amount) FROM ff_private.ff360_purchase_invoice_match_lines WHERE match_id=matched)<>500 OR (SELECT quantity FROM ff_private.ff360_inventory_balances WHERE warehouse_id=wh AND material_id=mat)<>5 OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries) THEN RAISE EXCEPTION 'matching double-counted stock or posted ledger';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback invoice matching QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_invoice_matches) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_receipts) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;