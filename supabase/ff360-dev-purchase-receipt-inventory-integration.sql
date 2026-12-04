-- F8 / decision 41: private approved purchase line and partial receipt, no AP posting.
BEGIN;
CREATE TABLE ff_private.ff360_purchase_supplier_refs(
 supplier_id uuid PRIMARY KEY,knowledge_source text NOT NULL CHECK(knowledge_source='Fresh Fries Knowledge Hub'),
 knowledge_record_ref text NOT NULL CHECK(length(btrim(knowledge_record_ref)) BETWEEN 1 AND 160),
 verified boolean NOT NULL DEFAULT false,verification_ref text,
 CHECK(NOT verified OR (verification_ref IS NOT NULL AND length(btrim(verification_ref)) BETWEEN 5 AND 300)));
CREATE TABLE ff_private.ff360_inventory_unit_conversions(
 material_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_materials(id),
 purchase_unit text NOT NULL CHECK(length(btrim(purchase_unit)) BETWEEN 1 AND 40),
 base_unit_snapshot text NOT NULL CHECK(length(btrim(base_unit_snapshot)) BETWEEN 1 AND 40),
 factor numeric(20,6) NOT NULL CHECK(factor>0),approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 PRIMARY KEY(material_id,purchase_unit),CHECK(purchase_unit<>base_unit_snapshot));
CREATE TABLE ff_private.ff360_purchase_orders(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),request_id uuid NOT NULL UNIQUE,request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 supplier_id uuid NOT NULL REFERENCES ff_private.ff360_purchase_supplier_refs(supplier_id),
 warehouse_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_warehouses(id),branch_id uuid REFERENCES public.ff_branches(id),
 order_reference text NOT NULL CHECK(length(btrim(order_reference)) BETWEEN 1 AND 160),approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 approved_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),business_date date NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development'),UNIQUE(supplier_id,order_reference));
CREATE TABLE ff_private.ff360_purchase_order_lines(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),order_id uuid NOT NULL REFERENCES ff_private.ff360_purchase_orders(id),line_no integer NOT NULL CHECK(line_no BETWEEN 1 AND 100),
 material_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_materials(id),purchase_unit text NOT NULL,base_unit text NOT NULL,
 unit_factor numeric(20,6) NOT NULL CHECK(unit_factor>0),ordered_quantity numeric(20,6) NOT NULL CHECK(ordered_quantity>0),
 ordered_base_quantity numeric(20,6) NOT NULL CHECK(ordered_base_quantity>0 AND ordered_base_quantity=ordered_quantity*unit_factor),
 quoted_unit_price numeric(18,2) NOT NULL CHECK(quoted_unit_price>=0),
 quoted_total numeric(18,2) GENERATED ALWAYS AS (round(ordered_quantity*quoted_unit_price,2)) STORED,UNIQUE(order_id,line_no));
CREATE TABLE ff_private.ff360_purchase_receipts(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),request_id uuid NOT NULL UNIQUE,request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 order_line_id uuid NOT NULL REFERENCES ff_private.ff360_purchase_order_lines(id),
 stock_movement_id uuid NOT NULL UNIQUE REFERENCES ff_private.ff360_inventory_movements(id),
 receipt_reference text NOT NULL CHECK(length(btrim(receipt_reference)) BETWEEN 1 AND 160),
 received_quantity numeric(20,6) NOT NULL CHECK(received_quantity>0),received_base_quantity numeric(20,6) NOT NULL CHECK(received_base_quantity>0),
 evidence_ref text NOT NULL CHECK(length(btrim(evidence_ref)) BETWEEN 5 AND 300),approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 received_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),received_at timestamptz NOT NULL DEFAULT clock_timestamp(),UNIQUE(order_line_id,receipt_reference));
ALTER TABLE ff_private.ff360_purchase_supplier_refs ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_inventory_unit_conversions ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_purchase_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_purchase_order_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_purchase_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_purchase_supplier_refs,ff_private.ff360_inventory_unit_conversions,ff_private.ff360_purchase_orders,ff_private.ff360_purchase_order_lines,ff_private.ff360_purchase_receipts FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_po_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_purchase_orders FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE TRIGGER ff360_po_line_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_purchase_order_lines FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE TRIGGER ff360_receipt_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_purchase_receipts FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE FUNCTION ff_private.ff360_purchase_dev_guard(p_branch uuid) RETURNS void LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'purchase manager scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND enabled AND acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'purchase development gate disabled' USING ERRCODE='55000';END IF;
END $fn$;
CREATE FUNCTION ff_private.ff360_purchase_order_dev(p_request uuid,p_branch uuid,p_supplier uuid,p_warehouse uuid,p_ref text,p_approval text,p_lines jsonb)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE w ff_private.ff360_inventory_warehouses%ROWTYPE;m ff_private.ff360_inventory_materials%ROWTYPE;c ff_private.ff360_inventory_unit_conversions%ROWTYPE;old ff_private.ff360_purchase_orders%ROWTYPE;row_value record;factor numeric;qty numeric;price numeric;unit_value text;id_key uuid;digest text;ref text:=btrim(p_ref);approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 IF p_request IS NULL OR p_supplier IS NULL OR p_warehouse IS NULL OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 OR jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) NOT BETWEEN 1 AND 100 OR octet_length(p_lines::text)>100000 THEN RAISE EXCEPTION 'invalid purchase authorization' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('scope',p_branch,'supplier',p_supplier,'warehouse',p_warehouse,'ref',ref,'approval',approval,'lines',p_lines)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-purchase-order:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_purchase_orders WHERE request_id=p_request;
 IF FOUND THEN IF old.approved_by IS DISTINCT FROM auth.uid() OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'purchase order request conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_supplier_refs WHERE supplier_id=p_supplier AND verified AND verification_ref IS NOT NULL) THEN RAISE EXCEPTION 'supplier identity not verified' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=p_warehouse AND active FOR SHARE;
 IF NOT FOUND OR w.branch_id IS DISTINCT FROM p_branch OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) THEN RAISE EXCEPTION 'warehouse outside order scope' USING ERRCODE='42501';END IF;
 INSERT INTO ff_private.ff360_purchase_orders(request_id,request_hash,supplier_id,warehouse_id,branch_id,order_reference,approval_ref,approved_by,business_date)
 VALUES(p_request,digest,p_supplier,p_warehouse,p_branch,ref,approval,auth.uid(),public.ff_business_date(now())) RETURNING id INTO id_key;
 FOR row_value IN SELECT j,n FROM jsonb_array_elements(p_lines) WITH ORDINALITY e(j,n) LOOP
 IF jsonb_typeof(row_value.j) IS DISTINCT FROM 'object' OR jsonb_typeof(row_value.j->'material_id') IS DISTINCT FROM 'string' OR jsonb_typeof(row_value.j->'unit') IS DISTINCT FROM 'string' OR jsonb_typeof(row_value.j->'qty') IS DISTINCT FROM 'number' OR jsonb_typeof(row_value.j->'unit_price') IS DISTINCT FROM 'number' THEN RAISE EXCEPTION 'invalid purchase line' USING ERRCODE='22023';END IF;
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=(row_value.j->>'material_id')::uuid AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'material unavailable' USING ERRCODE='22023';END IF;
 qty:=(row_value.j->>'qty')::numeric;price:=(row_value.j->>'unit_price')::numeric;unit_value:=btrim(row_value.j->>'unit');
 IF qty<=0 OR qty>1000000000 OR qty<>round(qty,6) OR price<0 OR price>100000000000 OR price<>round(price,2) OR length(unit_value) NOT BETWEEN 1 AND 40 THEN RAISE EXCEPTION 'invalid purchase amount' USING ERRCODE='22023';END IF;
 factor:=1;
 IF unit_value<>m.base_unit THEN
 SELECT * INTO c FROM ff_private.ff360_inventory_unit_conversions WHERE material_id=m.id AND purchase_unit=unit_value AND base_unit_snapshot=m.base_unit FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'approved unit conversion required' USING ERRCODE='22023';END IF;factor:=c.factor;END IF;
 IF qty*factor<>round(qty*factor,6) OR qty*factor>100000000000 THEN RAISE EXCEPTION 'unit conversion exceeds supported precision' USING ERRCODE='22023';END IF;
 INSERT INTO ff_private.ff360_purchase_order_lines(order_id,line_no,material_id,purchase_unit,base_unit,unit_factor,ordered_quantity,ordered_base_quantity,quoted_unit_price)
 VALUES(id_key,row_value.n,m.id,unit_value,m.base_unit,factor,qty,qty*factor,price);
 END LOOP;RETURN id_key;
END $fn$;
CREATE FUNCTION ff_private.ff360_purchase_receive_dev(p_request uuid,p_branch uuid,p_line uuid,p_quantity numeric,p_ref text,p_evidence text,p_approval text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE l ff_private.ff360_purchase_order_lines%ROWTYPE;o ff_private.ff360_purchase_orders%ROWTYPE;old ff_private.ff360_purchase_receipts%ROWTYPE;ref text:=btrim(p_ref);evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);digest text;received numeric;movement uuid;id_key uuid;
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(p_branch);
 IF p_request IS NULL OR p_line IS NULL OR p_quantity IS NULL OR p_quantity::text IN ('NaN','Infinity','-Infinity') OR p_quantity<=0 OR p_quantity>1000000000 OR p_quantity<>round(p_quantity,6) OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'invalid receipt evidence or quantity' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'line',p_line,'qty',p_quantity,'ref',ref,'evidence',evidence,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-purchase-receipt:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_purchase_receipts WHERE request_id=p_request;
 IF FOUND THEN IF old.received_by IS DISTINCT FROM auth.uid() OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'receipt request conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 SELECT * INTO l FROM ff_private.ff360_purchase_order_lines WHERE id=p_line FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'purchase line unavailable' USING ERRCODE='42501';END IF;
 SELECT * INTO o FROM ff_private.ff360_purchase_orders WHERE id=l.order_id AND branch_id IS NOT DISTINCT FROM p_branch;
 IF NOT FOUND THEN RAISE EXCEPTION 'purchase line outside branch scope' USING ERRCODE='42501';END IF;
 SELECT coalesce(sum(received_quantity),0) INTO received FROM ff_private.ff360_purchase_receipts WHERE order_line_id=l.id;
 IF received+p_quantity>l.ordered_quantity OR p_quantity*l.unit_factor<>round(p_quantity*l.unit_factor,6) THEN RAISE EXCEPTION 'receipt exceeds authorized quantity or precision' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=l.material_id AND active AND base_unit=l.base_unit) THEN RAISE EXCEPTION 'material base unit changed' USING ERRCODE='22023';END IF;
 movement:=ff_private.ff360_inventory_move_dev(p_request,p_branch,'receipt',l.material_id,NULL,o.warehouse_id,p_quantity*l.unit_factor,'PO-RECEIPT:'||p_request::text,'Receipt against authorized purchase',approval);
 INSERT INTO ff_private.ff360_purchase_receipts(request_id,request_hash,order_line_id,stock_movement_id,receipt_reference,received_quantity,received_base_quantity,evidence_ref,approval_ref,received_by)
 VALUES(p_request,digest,l.id,movement,ref,p_quantity,p_quantity*l.unit_factor,evidence,approval,auth.uid()) RETURNING id INTO id_key;
 RETURN id_key;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_purchase_dev_guard(uuid),ff_private.ff360_purchase_order_dev(uuid,uuid,uuid,uuid,text,text,jsonb),ff_private.ff360_purchase_receive_dev(uuid,uuid,uuid,numeric,text,text,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE VIEW ff_private.ff360_purchase_receipt_progress WITH(security_invoker=true,security_barrier=true) AS
SELECT o.id order_id,o.supplier_id,o.branch_id,o.warehouse_id,l.id line_id,l.material_id,l.purchase_unit,l.base_unit,l.ordered_quantity,l.ordered_base_quantity,l.quoted_unit_price,l.quoted_total,
 coalesce(sum(r.received_quantity),0) received_quantity,l.ordered_quantity-coalesce(sum(r.received_quantity),0) remaining_quantity,
 coalesce(sum(r.received_base_quantity),0) received_base_quantity,coalesce(sum(r.received_quantity),0)=l.ordered_quantity fully_received
FROM ff_private.ff360_purchase_orders o JOIN ff_private.ff360_purchase_order_lines l ON l.order_id=o.id LEFT JOIN ff_private.ff360_purchase_receipts r ON r.order_line_id=l.id GROUP BY o.id,l.id;
REVOKE ALL ON ff_private.ff360_purchase_receipt_progress FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;b2 uuid;sup uuid:=gen_random_uuid();mat uuid;w uuid;po uuid;qa_line uuid;rc uuid;req uuid:=gen_random_uuid();rr uuid:=gen_random_uuid();ls jsonb;
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active;
 SELECT id INTO STRICT b2 FROM public.ff_branches WHERE code='sam_mall' AND active;
 IF m IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 BEGIN PERFORM ff_private.ff360_purchase_dev_guard(b);RAISE EXCEPTION 'gate bypass';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_purchase_supplier_refs(supplier_id,knowledge_source,knowledge_record_ref) VALUES(sup,'Fresh Fries Knowledge Hub','QA synthetic only');
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES('QA-PURCHASE','QA material','raw','kg','QA approval') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-PURCHASE','QA warehouse','branch',b,'QA approval') RETURNING id INTO w;
 ls:=jsonb_build_array(jsonb_build_object('material_id',mat,'unit','box','qty',5,'unit_price',100));
 BEGIN PERFORM ff_private.ff360_purchase_order_dev(req,b,sup,w,'QA-PO','QA approval',ls);RAISE EXCEPTION 'unverified supplier accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 UPDATE ff_private.ff360_purchase_supplier_refs SET verified=true,verification_ref='QA synthetic verification' WHERE supplier_id=sup;
 BEGIN PERFORM ff_private.ff360_purchase_order_dev(req,b,sup,w,'QA-PO','QA approval',ls);RAISE EXCEPTION 'unknown conversion accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 INSERT INTO ff_private.ff360_inventory_unit_conversions(material_id,purchase_unit,base_unit_snapshot,factor,approval_ref) VALUES(mat,'box','kg',10,'QA synthetic conversion');
 po:=ff_private.ff360_purchase_order_dev(req,b,sup,w,'QA-PO','QA approval',ls);
 IF po IS DISTINCT FROM ff_private.ff360_purchase_order_dev(req,b,sup,w,'QA-PO','QA approval',ls) THEN RAISE EXCEPTION 'order replay failed';END IF;
 SELECT id INTO STRICT qa_line FROM ff_private.ff360_purchase_order_lines WHERE order_id=po;
 BEGIN PERFORM ff_private.ff360_purchase_receive_dev(rr,b,qa_line,2,'QA-R1','QA evidence','QA approval');RAISE EXCEPTION 'implicit opening accepted';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b,'opening',mat,NULL,w,0,'QA-OPEN-PURCHASE','QA explicit zero','QA approval');
 rc:=ff_private.ff360_purchase_receive_dev(rr,b,qa_line,2,'QA-R1','QA evidence','QA approval');
 IF rc IS DISTINCT FROM ff_private.ff360_purchase_receive_dev(rr,b,qa_line,2,'QA-R1','QA evidence','QA approval') THEN RAISE EXCEPTION 'receipt replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_purchase_receive_dev(gen_random_uuid(),b,qa_line,1,'QA-R1','QA evidence','QA approval');RAISE EXCEPTION 'duplicate receipt accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_purchase_receive_dev(gen_random_uuid(),b,qa_line,4,'QA-R2','QA evidence','QA approval');RAISE EXCEPTION 'excess receipt accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_purchase_receive_dev(gen_random_uuid(),b2,qa_line,1,'QA-R3','QA evidence','QA approval');RAISE EXCEPTION 'wrong branch accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
 PERFORM ff_private.ff360_purchase_receive_dev(gen_random_uuid(),b,qa_line,3,'QA-R2','QA evidence','QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_receipt_progress v WHERE v.line_id=qa_line AND v.fully_received AND v.received_base_quantity=50 AND v.quoted_total=500) OR (SELECT quantity FROM ff_private.ff360_inventory_balances WHERE material_id=mat AND warehouse_id=w)<>50 OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_reconciliation WHERE NOT consistent) THEN RAISE EXCEPTION 'purchase and inventory reconciliation failed';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback purchase fixtures';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_orders) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_receipts) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_supplier_refs) THEN RAISE EXCEPTION 'purchase fixture residue';END IF;
END $qa$;
COMMIT;