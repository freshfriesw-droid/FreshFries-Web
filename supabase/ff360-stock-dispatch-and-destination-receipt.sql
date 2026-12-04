-- F8 decision 39: explicit dispatch and destination receipt of stock.
-- Existing atomic confirmed transfer remains available. No opening stock or financial posting.
BEGIN;
CREATE TABLE ff_private.ff360_stock_dispatches(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),request_id uuid NOT NULL UNIQUE,
 request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 shipment_ref text NOT NULL UNIQUE CHECK(length(btrim(shipment_ref)) BETWEEN 1 AND 160),
 material_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_materials(id),
 from_warehouse_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_warehouses(id),
 to_warehouse_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_warehouses(id),
 quantity numeric(20,6) NOT NULL CHECK(quantity>0 AND quantity::text NOT IN ('NaN','Infinity','-Infinity')),
 unit_snapshot text NOT NULL,issue_movement_id uuid NOT NULL UNIQUE REFERENCES ff_private.ff360_inventory_movements(id),
 dispatched_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 evidence_ref text NOT NULL CHECK(length(btrim(evidence_ref)) BETWEEN 5 AND 300),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 dispatched_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK(from_warehouse_id<>to_warehouse_id),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development'));
CREATE TABLE ff_private.ff360_stock_dispatch_receipts(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),request_id uuid NOT NULL UNIQUE,
 request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 dispatch_id uuid NOT NULL UNIQUE REFERENCES ff_private.ff360_stock_dispatches(id),
 receipt_movement_id uuid NOT NULL UNIQUE REFERENCES ff_private.ff360_inventory_movements(id),
 received_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 evidence_ref text NOT NULL CHECK(length(btrim(evidence_ref)) BETWEEN 5 AND 300),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 received_at timestamptz NOT NULL DEFAULT clock_timestamp());
ALTER TABLE ff_private.ff360_stock_dispatches ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_stock_dispatch_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_stock_dispatches,ff_private.ff360_stock_dispatch_receipts FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_stock_dispatch_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_stock_dispatches FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE TRIGGER ff360_stock_dispatch_receipt_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_stock_dispatch_receipts FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE FUNCTION ff_private.ff360_dispatch_stock_dev(p_request uuid,p_ref text,p_material uuid,p_from uuid,p_to uuid,p_quantity numeric,p_evidence text,p_approval text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE old ff_private.ff360_stock_dispatches%ROWTYPE;m ff_private.ff360_inventory_materials%ROWTYPE;w ff_private.ff360_inventory_warehouses%ROWTYPE;wh_key uuid;move_key uuid;key_id uuid;digest text;ref text:=btrim(p_ref);evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(NULL);
 IF p_request IS NULL OR p_material IS NULL OR p_from IS NULL OR p_to IS NULL OR p_from=p_to OR p_quantity IS NULL OR p_quantity::text IN ('NaN','Infinity','-Infinity') OR p_quantity<=0 OR p_quantity>100000000000 OR p_quantity<>round(p_quantity,6) OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'explicit dispatch quantity and evidence required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('ref',ref,'material',p_material,'from',p_from,'to',p_to,'qty',p_quantity,'evidence',evidence,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-dispatch:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_stock_dispatches WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.dispatched_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'dispatch request conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=p_material AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'material unavailable' USING ERRCODE='22023';END IF;
 FOR wh_key IN SELECT x FROM unnest(ARRAY[p_from,p_to]) t(x) ORDER BY x LOOP
  SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=wh_key AND active FOR SHARE;
  IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) THEN RAISE EXCEPTION 'warehouse unavailable' USING ERRCODE='42501';END IF;
  IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_balances WHERE warehouse_id=wh_key AND material_id=p_material) THEN RAISE EXCEPTION 'explicit openings required in both warehouses' USING ERRCODE='55000';END IF;
 END LOOP;
 move_key:=ff_private.ff360_inventory_move_dev(p_request,NULL,'issue',p_material,p_from,NULL,p_quantity,'TRANSIT-DISPATCH:'||p_request::text,'Dispatch confirmed, stock in transit',approval);
 INSERT INTO ff_private.ff360_stock_dispatches(request_id,request_hash,shipment_ref,material_id,from_warehouse_id,to_warehouse_id,quantity,unit_snapshot,issue_movement_id,dispatched_by,evidence_ref,approval_ref)
 VALUES(p_request,digest,ref,p_material,p_from,p_to,p_quantity,m.base_unit,move_key,auth.uid(),evidence,approval) RETURNING id INTO key_id;
 RETURN key_id;
END $fn$;
CREATE FUNCTION ff_private.ff360_receive_dispatched_stock_dev(p_request uuid,p_dispatch uuid,p_quantity numeric,p_evidence text,p_approval text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE d ff_private.ff360_stock_dispatches%ROWTYPE;old ff_private.ff360_stock_dispatch_receipts%ROWTYPE;move_key uuid;key_id uuid;digest text;evidence text:=btrim(p_evidence);approval text:=btrim(p_approval);
BEGIN
 PERFORM ff_private.ff360_purchase_dev_guard(NULL);
 IF p_request IS NULL OR p_dispatch IS NULL OR p_quantity IS NULL OR p_quantity::text IN ('NaN','Infinity','-Infinity') OR p_quantity<=0 OR p_quantity<>round(p_quantity,6) OR coalesce(length(evidence),0) NOT BETWEEN 5 AND 300 OR coalesce(length(approval),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'receipt quantity and evidence required' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('dispatch',p_dispatch,'qty',p_quantity,'evidence',evidence,'approval',approval)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-dispatch-receipt:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_stock_dispatch_receipts WHERE request_id=p_request;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM digest OR old.received_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'dispatch receipt conflict' USING ERRCODE='23505';END IF;RETURN old.id;END IF;
 SELECT * INTO d FROM ff_private.ff360_stock_dispatches WHERE id=p_dispatch FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'dispatch unavailable' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_stock_dispatch_receipts WHERE dispatch_id=d.id) THEN RAISE EXCEPTION 'dispatch already received' USING ERRCODE='23505';END IF;
 IF p_quantity IS DISTINCT FROM d.quantity THEN RAISE EXCEPTION 'quantity discrepancy requires separate review' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=d.material_id AND active AND base_unit=d.unit_snapshot) THEN RAISE EXCEPTION 'material unit changed' USING ERRCODE='22023';END IF;
 move_key:=ff_private.ff360_inventory_move_dev(p_request,NULL,'receipt',d.material_id,NULL,d.to_warehouse_id,d.quantity,'TRANSIT-RECEIVE:'||p_request::text,'Destination receipt confirmed',approval);
 INSERT INTO ff_private.ff360_stock_dispatch_receipts(request_id,request_hash,dispatch_id,receipt_movement_id,received_by,evidence_ref,approval_ref)
 VALUES(p_request,digest,d.id,move_key,auth.uid(),evidence,approval) RETURNING id INTO key_id;
 RETURN key_id;
END $fn$;
CREATE FUNCTION ff_private.ff360_validate_stock_transit_link() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE d ff_private.ff360_stock_dispatches%ROWTYPE;r ff_private.ff360_stock_dispatch_receipts%ROWTYPE;m ff_private.ff360_inventory_movements%ROWTYPE;is_receipt boolean:=false;
BEGIN
 IF TG_TABLE_NAME='ff360_inventory_movements' THEN
  IF NEW.source_ref LIKE 'TRANSIT-DISPATCH:%' THEN SELECT * INTO d FROM ff_private.ff360_stock_dispatches WHERE issue_movement_id=NEW.id;
  ELSIF NEW.source_ref LIKE 'TRANSIT-RECEIVE:%' THEN is_receipt:=true;SELECT * INTO r FROM ff_private.ff360_stock_dispatch_receipts WHERE receipt_movement_id=NEW.id;
  ELSE RETURN NULL;END IF;
 ELSIF TG_TABLE_NAME='ff360_stock_dispatches' THEN SELECT * INTO d FROM ff_private.ff360_stock_dispatches WHERE id=NEW.id;
 ELSE is_receipt:=true;SELECT * INTO r FROM ff_private.ff360_stock_dispatch_receipts WHERE id=NEW.id;END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'transit source missing' USING ERRCODE='23514';END IF;
 IF is_receipt THEN
  SELECT * INTO STRICT d FROM ff_private.ff360_stock_dispatches WHERE id=r.dispatch_id;
  SELECT * INTO STRICT m FROM ff_private.ff360_inventory_movements WHERE id=r.receipt_movement_id;
  IF m.request_id IS DISTINCT FROM r.request_id OR m.source_ref IS DISTINCT FROM 'TRANSIT-RECEIVE:'||r.request_id::text OR m.movement_kind<>'receipt' OR m.scope_branch_id IS NOT NULL OR m.from_warehouse_id IS NOT NULL OR m.to_warehouse_id IS DISTINCT FROM d.to_warehouse_id OR m.material_id IS DISTINCT FROM d.material_id OR m.quantity IS DISTINCT FROM d.quantity OR m.unit_snapshot IS DISTINCT FROM d.unit_snapshot OR m.created_by IS DISTINCT FROM r.received_by OR m.approval_ref IS DISTINCT FROM r.approval_ref THEN RAISE EXCEPTION 'transit receipt mismatch' USING ERRCODE='23514';END IF;
 ELSE
  SELECT * INTO STRICT m FROM ff_private.ff360_inventory_movements WHERE id=d.issue_movement_id;
  IF m.request_id IS DISTINCT FROM d.request_id OR m.source_ref IS DISTINCT FROM 'TRANSIT-DISPATCH:'||d.request_id::text OR m.movement_kind<>'issue' OR m.scope_branch_id IS NOT NULL OR m.from_warehouse_id IS DISTINCT FROM d.from_warehouse_id OR m.to_warehouse_id IS NOT NULL OR m.material_id IS DISTINCT FROM d.material_id OR m.quantity IS DISTINCT FROM d.quantity OR m.unit_snapshot IS DISTINCT FROM d.unit_snapshot OR m.created_by IS DISTINCT FROM d.dispatched_by OR m.approval_ref IS DISTINCT FROM d.approval_ref THEN RAISE EXCEPTION 'transit dispatch mismatch' USING ERRCODE='23514';END IF;
 END IF;
 RETURN NULL;
END $fn$;
CREATE CONSTRAINT TRIGGER ff360_transit_dispatch_guard AFTER INSERT ON ff_private.ff360_stock_dispatches DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_validate_stock_transit_link();
CREATE CONSTRAINT TRIGGER ff360_transit_receipt_guard AFTER INSERT ON ff_private.ff360_stock_dispatch_receipts DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_validate_stock_transit_link();
CREATE CONSTRAINT TRIGGER ff360_transit_movement_guard AFTER INSERT ON ff_private.ff360_inventory_movements DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_validate_stock_transit_link();
REVOKE ALL ON FUNCTION ff_private.ff360_dispatch_stock_dev(uuid,text,uuid,uuid,uuid,numeric,text,text),ff_private.ff360_receive_dispatched_stock_dev(uuid,uuid,numeric,text,text),ff_private.ff360_validate_stock_transit_link() FROM PUBLIC,anon,authenticated,service_role;
CREATE VIEW ff_private.ff360_stock_in_transit WITH(security_invoker=true,security_barrier=true) AS
SELECT d.id,d.material_id,d.from_warehouse_id,d.to_warehouse_id,d.quantity,d.unit_snapshot,d.dispatched_at
FROM ff_private.ff360_stock_dispatches d LEFT JOIN ff_private.ff360_stock_dispatch_receipts r ON r.dispatch_id=d.id WHERE r.id IS NULL;
REVOKE ALL ON ff_private.ff360_stock_in_transit FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;mat uuid;w1 uuid;w2 uuid;dispatch_key uuid;receipt_key uuid;req uuid:=gen_random_uuid();rr uuid:=gen_random_uuid();bad uuid;
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active;
 IF m IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES('QA-TRANSIT','QA material','raw','kg','QA approval') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-TRANSIT-SOURCE','QA central','central',NULL,'QA approval') RETURNING id INTO w1;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-TRANSIT-DEST','QA branch','branch',b,'QA approval') RETURNING id INTO w2;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),NULL,'opening',mat,NULL,w1,100,'QA-T-OPEN1','QA opening','QA approval');
 BEGIN PERFORM ff_private.ff360_dispatch_stock_dev(req,'QA-T-1',mat,w1,w2,30,'QA evidence','QA approval');RAISE EXCEPTION 'destination opening bypass';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b,'opening',mat,NULL,w2,10,'QA-T-OPEN2','QA opening','QA approval');
 dispatch_key:=ff_private.ff360_dispatch_stock_dev(req,'QA-T-1',mat,w1,w2,30,'QA evidence','QA approval');
 IF dispatch_key IS DISTINCT FROM ff_private.ff360_dispatch_stock_dev(req,'QA-T-1',mat,w1,w2,30,'QA evidence','QA approval') THEN RAISE EXCEPTION 'dispatch replay failed';END IF;
 SET CONSTRAINTS ALL IMMEDIATE;
 IF (SELECT quantity FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w1 AND material_id=mat)<>70 OR (SELECT quantity FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w2 AND material_id=mat)<>10 OR (SELECT sum(quantity) FROM ff_private.ff360_stock_in_transit WHERE material_id=mat)<>30 THEN RAISE EXCEPTION 'in transit stock not conserved';END IF;
 BEGIN SET CONSTRAINTS ALL DEFERRED;bad:=gen_random_uuid();PERFORM ff_private.ff360_inventory_move_dev(bad,NULL,'receipt',mat,NULL,w2,1,'TRANSIT-RECEIVE:'||bad::text,'QA orphan transit','QA approval');SET CONSTRAINTS ALL IMMEDIATE;RAISE EXCEPTION 'orphan transit receipt accepted';EXCEPTION WHEN check_violation THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_receive_dispatched_stock_dev(rr,dispatch_key,29,'QA receipt','QA approval');RAISE EXCEPTION 'quantity discrepancy accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 SET CONSTRAINTS ALL DEFERRED;
 receipt_key:=ff_private.ff360_receive_dispatched_stock_dev(rr,dispatch_key,30,'QA receipt','QA approval');
 IF receipt_key IS DISTINCT FROM ff_private.ff360_receive_dispatched_stock_dev(rr,dispatch_key,30,'QA receipt','QA approval') THEN RAISE EXCEPTION 'receipt replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_receive_dispatched_stock_dev(gen_random_uuid(),dispatch_key,30,'QA receipt','QA approval');RAISE EXCEPTION 'second receipt accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 SET CONSTRAINTS ALL IMMEDIATE;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_stock_in_transit WHERE id=dispatch_key) OR (SELECT quantity FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w2 AND material_id=mat)<>40 OR (SELECT sum(quantity) FROM ff_private.ff360_inventory_balances WHERE material_id=mat)<>110 OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_reconciliation WHERE NOT consistent) THEN RAISE EXCEPTION 'confirmed transfer failed conservation';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback transit QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_stock_dispatches) OR EXISTS(SELECT 1 FROM ff_private.ff360_stock_dispatch_receipts) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;