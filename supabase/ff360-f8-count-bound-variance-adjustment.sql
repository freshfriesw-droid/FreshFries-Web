-- Applied migration 20261204092243
-- F8: independently authorized count variance adjustments use the existing movement engine.
-- Reserved COUNT: reference is bound to one immutable observation at the insert boundary.
SET LOCAL lock_timeout='3s';
LOCK TABLE ff_private.ff360_inventory_movements IN ACCESS EXCLUSIVE MODE;
DO $qa$ BEGIN
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_count_observations) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'unexpected operational inventory history or active gate';END IF;
END $qa$;
ALTER TABLE ff_private.ff360_inventory_movements
 ADD COLUMN count_observation_id uuid REFERENCES ff_private.ff360_inventory_count_observations(id),
 ADD CONSTRAINT ff360_count_adjustment_once UNIQUE(count_observation_id),
 ADD CONSTRAINT ff360_count_adjustment_reference CHECK((count_observation_id IS NULL AND source_ref NOT LIKE 'COUNT:%') OR (count_observation_id IS NOT NULL AND movement_kind='adjustment' AND source_ref='COUNT:'||count_observation_id::text));
CREATE FUNCTION ff_private.ff360_count_adjustment_matches(p_warehouse uuid,p_difference numeric,p_from uuid,p_to uuid,p_quantity numeric)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
SELECT coalesce(p_warehouse IS NOT NULL AND p_difference IS NOT NULL AND p_difference::text NOT IN ('NaN','Infinity','-Infinity') AND p_quantity IS NOT NULL AND p_quantity::text NOT IN ('NaN','Infinity','-Infinity') AND p_quantity>0 AND p_quantity=abs(p_difference) AND ((p_difference>0 AND p_from IS NULL AND p_to=p_warehouse) OR (p_difference<0 AND p_to IS NULL AND p_from=p_warehouse)),false)
$fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_count_adjustment_matches(uuid,numeric,uuid,uuid,numeric) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_count_adjustment_guard() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE c ff_private.ff360_inventory_count_observations%ROWTYPE; b ff_private.ff360_inventory_balances%ROWTYPE; m ff_private.ff360_inventory_materials%ROWTYPE; w ff_private.ff360_inventory_warehouses%ROWTYPE; count_key uuid;
BEGIN
 IF NEW.count_observation_id IS NULL AND NEW.source_ref NOT LIKE 'COUNT:%' THEN RETURN NEW;END IF;
 IF NOT ff_private.ff360_manager_context(NEW.scope_branch_id) OR NEW.created_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'count adjustment manager required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND enabled AND acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'inventory development gate disabled' USING ERRCODE='55000';END IF;
 IF NEW.movement_kind IS DISTINCT FROM 'adjustment' OR NEW.source_ref !~ '^COUNT:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN RAISE EXCEPTION 'invalid reserved count link' USING ERRCODE='22023';END IF;
 count_key:=substring(NEW.source_ref from 7)::uuid;
 IF NEW.count_observation_id IS NOT NULL AND NEW.count_observation_id IS DISTINCT FROM count_key THEN RAISE EXCEPTION 'count link mismatch' USING ERRCODE='22023';END IF;
 NEW.count_observation_id:=count_key;
 SELECT * INTO c FROM ff_private.ff360_inventory_count_observations WHERE id=count_key;
 IF NOT FOUND OR c.environment<>'development' OR NEW.material_id IS DISTINCT FROM c.material_id OR NEW.unit_snapshot IS DISTINCT FROM c.unit_snapshot OR NOT ff_private.ff360_count_adjustment_matches(c.warehouse_id,c.difference,NEW.from_warehouse_id,NEW.to_warehouse_id,NEW.quantity) OR coalesce(length(btrim(NEW.approval_ref)),0) NOT BETWEEN 5 AND 300 OR btrim(NEW.approval_ref)=btrim(c.authorization_ref) THEN RAISE EXCEPTION 'count variance or independent approval mismatch' USING ERRCODE='22023';END IF;
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=c.material_id AND active FOR SHARE;
 IF NOT FOUND OR m.base_unit IS DISTINCT FROM c.unit_snapshot THEN RAISE EXCEPTION 'count material no longer eligible' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=c.warehouse_id AND active FOR SHARE;
 IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (NEW.scope_branch_id IS NOT NULL AND NEW.scope_branch_id IS DISTINCT FROM w.branch_id) THEN RAISE EXCEPTION 'count outside warehouse scope' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-balance:'||w.id::text||':'||m.id::text,0));
 SELECT * INTO b FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w.id AND material_id=m.id FOR UPDATE;
 IF NOT FOUND OR b.quantity IS DISTINCT FROM c.book_quantity OR b.updated_at IS DISTINCT FROM c.book_updated_at OR b.opening_movement_id IS DISTINCT FROM c.opening_movement_id THEN RAISE EXCEPTION 'book changed after count; recount required' USING ERRCODE='40001';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_reconciliation r WHERE r.warehouse_id=w.id AND r.material_id=m.id AND r.consistent) THEN RAISE EXCEPTION 'book reconciliation required' USING ERRCODE='55000';END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_count_adjustment_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_count_adjustment_guard BEFORE INSERT ON ff_private.ff360_inventory_movements FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_count_adjustment_guard();
CREATE FUNCTION ff_private.ff360_inventory_adjust_count_dev(p_request uuid,p_branch uuid,p_count uuid,p_reason text,p_approval text) RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE c ff_private.ff360_inventory_count_observations%ROWTYPE;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'inventory manager scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND enabled AND acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'inventory development gate disabled' USING ERRCODE='55000';END IF;
 SELECT * INTO c FROM ff_private.ff360_inventory_count_observations WHERE id=p_count;
 IF NOT FOUND OR c.difference IS NULL OR c.difference=0 THEN RAISE EXCEPTION 'nonzero count variance required' USING ERRCODE='22023';END IF;
 RETURN ff_private.ff360_inventory_move_dev(p_request,p_branch,'adjustment',c.material_id,CASE WHEN c.difference<0 THEN c.warehouse_id END,CASE WHEN c.difference>0 THEN c.warehouse_id END,trim_scale(abs(c.difference)),'COUNT:'||c.id::text,p_reason,p_approval);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_inventory_adjust_count_dev(uuid,uuid,uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE TEMP TABLE ff360_count_adjustment_qa (LIKE ff_private.ff360_inventory_movements INCLUDING DEFAULTS INCLUDING CONSTRAINTS INCLUDING INDEXES) ON COMMIT DROP;
DO $qa$
DECLARE w uuid:=gen_random_uuid();m uuid:=gen_random_uuid();c uuid:=gen_random_uuid();actor uuid:=gen_random_uuid();denied boolean;h int:=0;
BEGIN
 IF NOT ff_private.ff360_count_adjustment_matches(w,2.125,NULL,w,2.125) OR NOT ff_private.ff360_count_adjustment_matches(w,-2.125,w,NULL,2.125) THEN RAISE EXCEPTION 'valid count directions rejected';END IF;h:=h+1;
 IF ff_private.ff360_count_adjustment_matches(w,-2,NULL,w,2) OR ff_private.ff360_count_adjustment_matches(w,2,w,NULL,2) THEN RAISE EXCEPTION 'reversed variance accepted';END IF;h:=h+1;
 IF ff_private.ff360_count_adjustment_matches(w,2,NULL,w,1.99) OR ff_private.ff360_count_adjustment_matches(w,0,NULL,w,0) OR ff_private.ff360_count_adjustment_matches(w,'NaN',NULL,w,1) THEN RAISE EXCEPTION 'wrong or invalid quantity accepted';END IF;h:=h+1;
 INSERT INTO pg_temp.ff360_count_adjustment_qa(request_id,request_hash,material_id,movement_kind,to_warehouse_id,quantity,unit_snapshot,source_ref,reason,approval_ref,created_by,business_date,count_observation_id) VALUES(gen_random_uuid(),repeat('a',64),m,'adjustment',w,2,'kg','COUNT:'||c::text,'QA reason','QA approval',actor,current_date,c);
 denied:=false;BEGIN INSERT INTO pg_temp.ff360_count_adjustment_qa(request_id,request_hash,material_id,movement_kind,to_warehouse_id,quantity,unit_snapshot,source_ref,reason,approval_ref,created_by,business_date,count_observation_id) VALUES(gen_random_uuid(),repeat('b',64),m,'adjustment',w,2,'kg','COUNT:'||c::text,'QA reason','QA approval',actor,current_date,c);EXCEPTION WHEN unique_violation THEN denied:=true;END;IF NOT denied THEN RAISE EXCEPTION 'duplicate count settlement allowed';END IF;h:=h+1;
 denied:=false;BEGIN INSERT INTO pg_temp.ff360_count_adjustment_qa(request_id,request_hash,material_id,movement_kind,to_warehouse_id,quantity,unit_snapshot,source_ref,reason,approval_ref,created_by,business_date) VALUES(gen_random_uuid(),repeat('c',64),m,'adjustment',w,2,'kg','COUNT:'||c::text,'QA reason','QA approval',actor,current_date);EXCEPTION WHEN check_violation THEN denied:=true;END;IF NOT denied THEN RAISE EXCEPTION 'unlinked reserved reference accepted';END IF;h:=h+1;
 denied:=false;BEGIN PERFORM ff_private.ff360_inventory_adjust_count_dev(gen_random_uuid(),NULL,c,'QA reason','QA approval');EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;IF NOT denied THEN RAISE EXCEPTION 'unbound adjustment accepted';END IF;h:=h+1;
 denied:=false;BEGIN INSERT INTO ff_private.ff360_inventory_movements(request_id,request_hash,material_id,movement_kind,to_warehouse_id,quantity,unit_snapshot,source_ref,reason,approval_ref,created_by,business_date,count_observation_id) VALUES(gen_random_uuid(),repeat('d',64),m,'adjustment',w,2,'kg','COUNT:'||c::text,'QA reason','QA approval',actor,current_date,c);EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;IF NOT denied THEN RAISE EXCEPTION 'unbound direct adjustment accepted';END IF;h:=h+1;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) x WHERE has_function_privilege(x,'ff_private.ff360_inventory_adjust_count_dev(uuid,uuid,uuid,text,text)','EXECUTE') OR has_function_privilege(x,'ff_private.ff360_count_adjustment_guard()','EXECUTE') OR has_function_privilege(x,'ff_private.ff360_count_adjustment_matches(uuid,numeric,uuid,uuid,numeric)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client grant';END IF;h:=h+1;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_count_observations) OR NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND NOT enabled) THEN RAISE EXCEPTION 'unexpected data or gate change';END IF;h:=h+1;
 IF h<>9 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;

