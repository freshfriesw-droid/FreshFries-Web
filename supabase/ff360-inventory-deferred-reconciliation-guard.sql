-- F8 inventory: enforce balance-to-movement equality at transaction completion.
BEGIN;
CREATE FUNCTION ff_private.ff360_inventory_balance_immutable_reference()
RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $fn$
BEGIN
 IF TG_OP='DELETE' OR ROW(OLD.warehouse_id,OLD.material_id,OLD.opening_movement_id) IS DISTINCT FROM ROW(NEW.warehouse_id,NEW.material_id,NEW.opening_movement_id) THEN RAISE EXCEPTION 'opening stock reference cannot be altered or deleted' USING ERRCODE='55000';END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER ff360_inventory_balance_ref_guard BEFORE UPDATE OR DELETE ON ff_private.ff360_inventory_balances FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_inventory_balance_immutable_reference();
CREATE FUNCTION ff_private.ff360_inventory_validate_reconciliation()
RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE material_key uuid; warehouses uuid[]; w uuid; b ff_private.ff360_inventory_balances%ROWTYPE; total numeric; opening_count bigint;
BEGIN
 material_key:=NEW.material_id;
 IF TG_TABLE_NAME='ff360_inventory_movements' THEN warehouses:=ARRAY[NEW.from_warehouse_id,NEW.to_warehouse_id];ELSE warehouses:=ARRAY[NEW.warehouse_id];END IF;
 FOR w IN SELECT DISTINCT x FROM unnest(warehouses) t(x) WHERE x IS NOT NULL LOOP
  SELECT * INTO b FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w AND material_id=material_key;
  IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements m WHERE m.id=b.opening_movement_id AND m.movement_kind='opening' AND m.material_id=material_key AND m.to_warehouse_id=w AND m.from_warehouse_id IS NULL) THEN RAISE EXCEPTION 'stock balance missing explicit matching opening' USING ERRCODE='23514';END IF;
  SELECT count(*) INTO opening_count FROM ff_private.ff360_inventory_movements m WHERE m.movement_kind='opening' AND m.material_id=material_key AND m.to_warehouse_id=w;
  SELECT sum(signed_quantity) INTO total FROM ff_private.ff360_inventory_effects WHERE warehouse_id=w AND material_id=material_key;
  IF opening_count<>1 OR total IS DISTINCT FROM b.quantity OR total<0 THEN RAISE EXCEPTION 'stock balance and movement journal mismatch' USING ERRCODE='23514';END IF;
 END LOOP;
 RETURN NULL;
END $fn$;
CREATE CONSTRAINT TRIGGER ff360_inventory_movement_reconciled AFTER INSERT ON ff_private.ff360_inventory_movements DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_inventory_validate_reconciliation();
CREATE CONSTRAINT TRIGGER ff360_inventory_balance_reconciled AFTER INSERT OR UPDATE ON ff_private.ff360_inventory_balances DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_inventory_validate_reconciliation();
REVOKE ALL ON FUNCTION ff_private.ff360_inventory_balance_immutable_reference(),ff_private.ff360_inventory_validate_reconciliation() FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;mat uuid;w1 uuid;w2 uuid;
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active;
 IF m IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES('QA-MATERIAL','QA material','raw','QA unit','QA approval') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-CENTRAL','QA central','central',NULL,'QA approval') RETURNING id INTO w1;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-BRANCH','QA branch','branch',b,'QA approval') RETURNING id INTO w2;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),NULL,'opening',mat,NULL,w1,100,'QA-OPEN-1','QA opening','QA approval');
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b,'opening',mat,NULL,w2,0,'QA-OPEN-2','QA opening','QA approval');
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),NULL,'transfer',mat,w1,w2,30,'QA-TRANSFER','QA transfer','QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_reconciliation WHERE NOT consistent) THEN RAISE EXCEPTION 'valid transfer failed reconciliation';END IF;
 BEGIN
 SET CONSTRAINTS ALL DEFERRED;
 UPDATE ff_private.ff360_inventory_balances SET quantity=quantity+1 WHERE warehouse_id=w2 AND material_id=mat;
 SET CONSTRAINTS ALL IMMEDIATE;
 RAISE EXCEPTION 'direct quantity drift accepted';
 EXCEPTION WHEN check_violation THEN NULL;END;
 BEGIN
 SET CONSTRAINTS ALL DEFERRED;
 INSERT INTO ff_private.ff360_inventory_movements(request_id,request_hash,material_id,movement_kind,to_warehouse_id,quantity,unit_snapshot,source_ref,reason,approval_ref,created_by,business_date) VALUES(gen_random_uuid(),repeat('0',64),mat,'receipt',w2,1,'QA unit','QA-RAW','QA direct receipt','QA approval',m,public.ff_business_date(now()));
 SET CONSTRAINTS ALL IMMEDIATE;
 RAISE EXCEPTION 'unbalanced direct movement accepted';
 EXCEPTION WHEN check_violation THEN NULL;END;
 BEGIN DELETE FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w2 AND material_id=mat;RAISE EXCEPTION 'opening balance deleted';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback reconciliation fixtures';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_balances) THEN RAISE EXCEPTION 'inventory fixture residue';END IF;
END $qa$;
COMMIT;