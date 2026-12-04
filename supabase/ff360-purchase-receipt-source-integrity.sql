-- F8: enforce exact purchase receipt/movement linkage at transaction completion.
BEGIN;
CREATE FUNCTION ff_private.ff360_purchase_validate_receipt_link()
RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE r ff_private.ff360_purchase_receipts%ROWTYPE; m ff_private.ff360_inventory_movements%ROWTYPE; l ff_private.ff360_purchase_order_lines%ROWTYPE; o ff_private.ff360_purchase_orders%ROWTYPE; received numeric;
BEGIN
 IF TG_TABLE_NAME='ff360_inventory_movements' THEN
  IF NEW.source_ref NOT LIKE 'PO-RECEIPT:%' THEN RETURN NULL;END IF;
  SELECT * INTO r FROM ff_private.ff360_purchase_receipts WHERE stock_movement_id=NEW.id;
 ELSE
  SELECT * INTO r FROM ff_private.ff360_purchase_receipts WHERE id=NEW.id;
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'purchase receipt or stock movement missing' USING ERRCODE='23514';END IF;
 SELECT * INTO STRICT l FROM ff_private.ff360_purchase_order_lines WHERE id=r.order_line_id;
 SELECT * INTO STRICT o FROM ff_private.ff360_purchase_orders WHERE id=l.order_id;
 SELECT * INTO STRICT m FROM ff_private.ff360_inventory_movements WHERE id=r.stock_movement_id;
 SELECT sum(received_quantity) INTO received FROM ff_private.ff360_purchase_receipts WHERE order_line_id=l.id;
 IF m.movement_kind IS DISTINCT FROM 'receipt' OR m.request_id IS DISTINCT FROM r.request_id OR m.source_ref IS DISTINCT FROM 'PO-RECEIPT:'||r.request_id::text
 OR m.scope_branch_id IS DISTINCT FROM o.branch_id OR m.material_id IS DISTINCT FROM l.material_id OR m.from_warehouse_id IS NOT NULL OR m.to_warehouse_id IS DISTINCT FROM o.warehouse_id
 OR m.unit_snapshot IS DISTINCT FROM l.base_unit OR m.quantity IS DISTINCT FROM r.received_base_quantity OR r.received_base_quantity IS DISTINCT FROM r.received_quantity*l.unit_factor
 OR m.created_by IS DISTINCT FROM r.received_by OR m.approval_ref IS DISTINCT FROM r.approval_ref OR received>l.ordered_quantity THEN
 RAISE EXCEPTION 'purchase receipt and stock movement mismatch' USING ERRCODE='23514';END IF;
 RETURN NULL;
END $fn$;
CREATE CONSTRAINT TRIGGER ff360_purchase_receipt_source_guard AFTER INSERT ON ff_private.ff360_purchase_receipts DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_purchase_validate_receipt_link();
CREATE CONSTRAINT TRIGGER ff360_purchase_stock_source_guard AFTER INSERT ON ff_private.ff360_inventory_movements DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_purchase_validate_receipt_link();
REVOKE ALL ON FUNCTION ff_private.ff360_purchase_validate_receipt_link() FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_purchase_receipt_serialize()
RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 PERFORM 1 FROM ff_private.ff360_purchase_order_lines WHERE id=NEW.order_line_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'purchase line unavailable' USING ERRCODE='23503';END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_purchase_receipt_serialize BEFORE INSERT ON ff_private.ff360_purchase_receipts FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_purchase_receipt_serialize();
REVOKE ALL ON FUNCTION ff_private.ff360_purchase_receipt_serialize() FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE manager_key uuid;session_key uuid;branch_key uuid;sup uuid:=gen_random_uuid();mat uuid;warehouse_key uuid;po uuid;line_key uuid;receipt_key uuid;request_key uuid;move_key uuid;payload jsonb;
BEGIN
 SELECT p.user_id,s.id INTO manager_key,session_key FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT branch_key FROM public.ff_branches WHERE code='cairo' AND active;
 IF manager_key IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',manager_key::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',manager_key,'session_id',session_key,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_purchase_supplier_refs(supplier_id,knowledge_source,knowledge_record_ref,verified,verification_ref) VALUES(sup,'Fresh Fries Knowledge Hub','QA synthetic only',true,'QA synthetic only');
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES('QA-RECEIPT-GUARD','QA material','raw','kg','QA approval') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-RECEIPT-GUARD','QA warehouse','branch',branch_key,'QA approval') RETURNING id INTO warehouse_key;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),branch_key,'opening',mat,NULL,warehouse_key,0,'QA-RG-OPEN','QA explicit opening','QA approval');
 payload:=jsonb_build_array(jsonb_build_object('material_id',mat,'unit','kg','qty',10,'unit_price',100));
 po:=ff_private.ff360_purchase_order_dev(gen_random_uuid(),branch_key,sup,warehouse_key,'QA-RG-PO','QA approval',payload);
 SELECT id INTO STRICT line_key FROM ff_private.ff360_purchase_order_lines WHERE order_id=po;
 receipt_key:=ff_private.ff360_purchase_receive_dev(gen_random_uuid(),branch_key,line_key,2,'QA-RG-1','QA evidence','QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_receipts WHERE id=receipt_key) THEN RAISE EXCEPTION 'valid receipt missing';END IF;
 BEGIN
 SET CONSTRAINTS ALL DEFERRED;
 request_key:=gen_random_uuid();PERFORM ff_private.ff360_inventory_move_dev(request_key,branch_key,'receipt',mat,NULL,warehouse_key,1,'PO-RECEIPT:'||request_key::text,'QA orphan movement','QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 RAISE EXCEPTION 'orphan purchase stock movement accepted';
 EXCEPTION WHEN check_violation THEN NULL;END;
 BEGIN
 SET CONSTRAINTS ALL DEFERRED;
 request_key:=gen_random_uuid();
 move_key:=ff_private.ff360_inventory_move_dev(request_key,branch_key,'receipt',mat,NULL,warehouse_key,1,'PO-RECEIPT:'||request_key::text,'QA wrong quantity','QA approval');
 INSERT INTO ff_private.ff360_purchase_receipts(request_id,request_hash,order_line_id,stock_movement_id,receipt_reference,received_quantity,received_base_quantity,evidence_ref,approval_ref,received_by) VALUES(request_key,repeat('0',64),line_key,move_key,'QA-RG-BAD',2,2,'QA evidence','QA approval',manager_key);
 SET CONSTRAINTS ALL IMMEDIATE;
 RAISE EXCEPTION 'mismatched direct receipt accepted';
 EXCEPTION WHEN check_violation THEN NULL;END;
 BEGIN
 SET CONSTRAINTS ALL DEFERRED;
 request_key:=gen_random_uuid();
 move_key:=ff_private.ff360_inventory_move_dev(request_key,branch_key,'receipt',mat,NULL,warehouse_key,9,'PO-RECEIPT:'||request_key::text,'QA excess receipt','QA approval');
 INSERT INTO ff_private.ff360_purchase_receipts(request_id,request_hash,order_line_id,stock_movement_id,receipt_reference,received_quantity,received_base_quantity,evidence_ref,approval_ref,received_by) VALUES(request_key,repeat('0',64),line_key,move_key,'QA-RG-EXCESS',9,9,'QA evidence','QA approval',manager_key);
 SET CONSTRAINTS ALL IMMEDIATE;
 RAISE EXCEPTION 'excess direct receipt accepted';
 EXCEPTION WHEN check_violation THEN NULL;END;
 IF (SELECT quantity FROM ff_private.ff360_inventory_balances WHERE warehouse_id=warehouse_key AND material_id=mat)<>2 OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_reconciliation WHERE NOT consistent) THEN RAISE EXCEPTION 'valid balance not preserved';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback receipt integrity QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_receipts) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;