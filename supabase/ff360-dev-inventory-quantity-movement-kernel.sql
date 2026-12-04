-- F8: private development quantity ledger. No real material, warehouse, cost, or opening seed.
BEGIN;
CREATE TABLE ff_private.ff360_inventory_dev_gate(
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),enabled boolean NOT NULL DEFAULT false,acceptance_ref text,
 CHECK(NOT enabled OR (acceptance_ref IS NOT NULL AND length(btrim(acceptance_ref)) BETWEEN 5 AND 300))
);
INSERT INTO ff_private.ff360_inventory_dev_gate(singleton,enabled) VALUES(true,false);
CREATE TABLE ff_private.ff360_inventory_materials(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),material_code text NOT NULL UNIQUE CHECK(material_code ~ '^[A-Z0-9][A-Z0-9._-]{1,59}$'),
 name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 150),material_kind text NOT NULL CHECK(material_kind IN ('raw','packaging','semi_finished')),
 base_unit text NOT NULL CHECK(length(btrim(base_unit)) BETWEEN 1 AND 40),active boolean NOT NULL DEFAULT true,
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),environment text NOT NULL DEFAULT 'development' CHECK(environment='development')
);
CREATE TABLE ff_private.ff360_inventory_warehouses(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),warehouse_code text NOT NULL UNIQUE CHECK(warehouse_code ~ '^[A-Z0-9][A-Z0-9._-]{1,59}$'),
 name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 150),warehouse_kind text NOT NULL CHECK(warehouse_kind IN ('central','branch')),
 branch_id uuid REFERENCES public.ff_branches(id),active boolean NOT NULL DEFAULT true,approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 CHECK((warehouse_kind='central' AND branch_id IS NULL) OR (warehouse_kind='branch' AND branch_id IS NOT NULL)),environment text NOT NULL DEFAULT 'development' CHECK(environment='development')
);
CREATE TABLE ff_private.ff360_inventory_movements(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),request_id uuid NOT NULL UNIQUE,request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 scope_branch_id uuid REFERENCES public.ff_branches(id),material_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_materials(id),
 movement_kind text NOT NULL CHECK(movement_kind IN ('opening','receipt','issue','transfer','waste','adjustment')),
 from_warehouse_id uuid REFERENCES ff_private.ff360_inventory_warehouses(id),to_warehouse_id uuid REFERENCES ff_private.ff360_inventory_warehouses(id),
 quantity numeric(20,6) NOT NULL CHECK(quantity>=0),unit_snapshot text NOT NULL,
 source_ref text NOT NULL CHECK(length(btrim(source_ref)) BETWEEN 1 AND 160),reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 5 AND 500),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),created_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 business_date date NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),environment text NOT NULL DEFAULT 'development' CHECK(environment='development'),
 UNIQUE(movement_kind,source_ref),
 CHECK((movement_kind='opening' AND from_warehouse_id IS NULL AND to_warehouse_id IS NOT NULL)
 OR (movement_kind='receipt' AND from_warehouse_id IS NULL AND to_warehouse_id IS NOT NULL AND quantity>0)
 OR (movement_kind IN ('issue','waste') AND from_warehouse_id IS NOT NULL AND to_warehouse_id IS NULL AND quantity>0)
 OR (movement_kind='transfer' AND from_warehouse_id IS NOT NULL AND to_warehouse_id IS NOT NULL AND from_warehouse_id<>to_warehouse_id AND quantity>0)
 OR (movement_kind='adjustment' AND ((from_warehouse_id IS NULL)<>(to_warehouse_id IS NULL)) AND quantity>0))
);
CREATE TABLE ff_private.ff360_inventory_balances(
 warehouse_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_warehouses(id),material_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_materials(id),
 opening_movement_id uuid NOT NULL UNIQUE REFERENCES ff_private.ff360_inventory_movements(id),quantity numeric(20,6) NOT NULL CHECK(quantity>=0),
 updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),PRIMARY KEY(warehouse_id,material_id)
);
CREATE INDEX ff360_inventory_from_idx ON ff_private.ff360_inventory_movements(from_warehouse_id,material_id,business_date);
CREATE INDEX ff360_inventory_to_idx ON ff_private.ff360_inventory_movements(to_warehouse_id,material_id,business_date);
ALTER TABLE ff_private.ff360_inventory_dev_gate ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_inventory_materials ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_inventory_warehouses ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_inventory_movements ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_inventory_balances ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_inventory_dev_gate,ff_private.ff360_inventory_materials,ff_private.ff360_inventory_warehouses,ff_private.ff360_inventory_movements,ff_private.ff360_inventory_balances FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_inventory_movement_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_inventory_movements FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE FUNCTION ff_private.ff360_inventory_move_dev(p_request uuid,p_branch uuid,p_kind text,p_material uuid,p_from uuid,p_to uuid,p_quantity numeric,p_ref text,p_reason text,p_approval text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE actor uuid:=auth.uid(); old ff_private.ff360_inventory_movements%ROWTYPE; material ff_private.ff360_inventory_materials%ROWTYPE; w ff_private.ff360_inventory_warehouses%ROWTYPE; row_balance ff_private.ff360_inventory_balances%ROWTYPE; id_key uuid;digest text;ref text:=btrim(p_ref);reason_value text:=btrim(p_reason);approval_value text:=btrim(p_approval);warehouse_key uuid;required_count int;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'inventory manager scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate g WHERE g.singleton AND g.enabled AND g.acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'inventory development gate disabled' USING ERRCODE='55000';END IF;
 IF p_request IS NULL OR p_material IS NULL OR p_kind IS NULL OR p_kind NOT IN ('opening','receipt','issue','transfer','waste','adjustment') OR p_quantity IS NULL OR p_quantity::text IN ('NaN','Infinity','-Infinity') OR p_quantity NOT BETWEEN 0 AND 100000000000 OR p_quantity<>round(p_quantity,6) OR coalesce(length(ref),0) NOT BETWEEN 1 AND 160 OR coalesce(length(reason_value),0) NOT BETWEEN 5 AND 500 OR coalesce(length(approval_value),0) NOT BETWEEN 5 AND 300 THEN RAISE EXCEPTION 'invalid inventory movement' USING ERRCODE='22023';END IF;
 IF NOT ((p_kind='opening' AND p_from IS NULL AND p_to IS NOT NULL) OR (p_kind='receipt' AND p_from IS NULL AND p_to IS NOT NULL AND p_quantity>0) OR (p_kind IN ('issue','waste') AND p_from IS NOT NULL AND p_to IS NULL AND p_quantity>0) OR (p_kind='transfer' AND p_from IS NOT NULL AND p_to IS NOT NULL AND p_from<>p_to AND p_quantity>0) OR (p_kind='adjustment' AND ((p_from IS NULL)<>(p_to IS NULL)) AND p_quantity>0)) THEN RAISE EXCEPTION 'invalid movement direction' USING ERRCODE='22023';END IF;
 digest:=encode(extensions.digest(jsonb_build_object('scope',p_branch,'kind',p_kind,'material',p_material,'from',p_from,'to',p_to,'quantity',p_quantity,'source',ref,'reason',reason_value,'approval',approval_value)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory:'||p_request::text,0));
 SELECT * INTO old FROM ff_private.ff360_inventory_movements WHERE request_id=p_request;
 IF FOUND THEN
  IF old.created_by IS DISTINCT FROM actor OR old.request_hash IS DISTINCT FROM digest THEN RAISE EXCEPTION 'inventory request conflict' USING ERRCODE='23505';END IF;
  RETURN old.id;
 END IF;
 SELECT * INTO material FROM ff_private.ff360_inventory_materials WHERE id=p_material AND active FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'approved material unavailable' USING ERRCODE='22023';END IF;
 -- Lock warehouses and their balances in the same deterministic order to serialize overlapping movements.
 FOR warehouse_key IN SELECT DISTINCT x FROM unnest(ARRAY[p_from,p_to]) t(x) WHERE x IS NOT NULL ORDER BY x LOOP
  SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=warehouse_key AND active FOR SHARE;
  IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (p_branch IS NOT NULL AND w.branch_id IS DISTINCT FROM p_branch) THEN RAISE EXCEPTION 'warehouse outside branch scope' USING ERRCODE='42501';END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-balance:'||warehouse_key::text||':'||p_material::text,0));
  SELECT * INTO row_balance FROM ff_private.ff360_inventory_balances WHERE warehouse_id=warehouse_key AND material_id=p_material FOR UPDATE;
  IF p_kind='opening' AND FOUND THEN RAISE EXCEPTION 'opening already recorded' USING ERRCODE='23505';END IF;
  IF p_kind<>'opening' AND NOT FOUND THEN RAISE EXCEPTION 'explicit approved opening required' USING ERRCODE='55000';END IF;
  IF p_kind<>'opening' AND warehouse_key=p_from AND row_balance.quantity<p_quantity THEN RAISE EXCEPTION 'insufficient stock' USING ERRCODE='22023';END IF;
 END LOOP;
 INSERT INTO ff_private.ff360_inventory_movements(request_id,request_hash,scope_branch_id,material_id,movement_kind,from_warehouse_id,to_warehouse_id,quantity,unit_snapshot,source_ref,reason,approval_ref,created_by,business_date)
 VALUES(p_request,digest,p_branch,p_material,p_kind,p_from,p_to,p_quantity,material.base_unit,ref,reason_value,approval_value,actor,public.ff_business_date(now())) RETURNING id INTO id_key;
 IF p_kind='opening' THEN
  INSERT INTO ff_private.ff360_inventory_balances(warehouse_id,material_id,opening_movement_id,quantity) VALUES(p_to,p_material,id_key,p_quantity);
 ELSE
  IF p_from IS NOT NULL THEN UPDATE ff_private.ff360_inventory_balances SET quantity=quantity-p_quantity,updated_at=clock_timestamp() WHERE warehouse_id=p_from AND material_id=p_material;END IF;
  IF p_to IS NOT NULL THEN UPDATE ff_private.ff360_inventory_balances SET quantity=quantity+p_quantity,updated_at=clock_timestamp() WHERE warehouse_id=p_to AND material_id=p_material;END IF;
 END IF;
 RETURN id_key;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_inventory_move_dev(uuid,uuid,text,uuid,uuid,uuid,numeric,text,text,text) FROM PUBLIC,anon,authenticated,service_role;
CREATE VIEW ff_private.ff360_inventory_effects WITH(security_invoker=true,security_barrier=true) AS
SELECT id movement_id,from_warehouse_id warehouse_id,material_id,business_date,movement_kind,-quantity signed_quantity FROM ff_private.ff360_inventory_movements WHERE from_warehouse_id IS NOT NULL
UNION ALL
SELECT id,to_warehouse_id,material_id,business_date,movement_kind,quantity FROM ff_private.ff360_inventory_movements WHERE to_warehouse_id IS NOT NULL;
CREATE VIEW ff_private.ff360_inventory_reconciliation WITH(security_invoker=true,security_barrier=true) AS
WITH journal AS(SELECT warehouse_id,material_id,sum(signed_quantity) journal_quantity FROM ff_private.ff360_inventory_effects GROUP BY warehouse_id,material_id)
SELECT coalesce(b.warehouse_id,j.warehouse_id) warehouse_id,coalesce(b.material_id,j.material_id) material_id,b.quantity recorded_quantity,j.journal_quantity,b.quantity-j.journal_quantity drift,
 (b.warehouse_id IS NOT NULL AND j.warehouse_id IS NOT NULL AND b.quantity=j.journal_quantity) consistent
FROM ff_private.ff360_inventory_balances b FULL JOIN journal j USING(warehouse_id,material_id);
REVOKE ALL ON ff_private.ff360_inventory_effects,ff_private.ff360_inventory_reconciliation FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b1 uuid;b2 uuid;mat uuid;w1 uuid;w2 uuid;w3 uuid;transfer_id uuid;req uuid:=gen_random_uuid();opening_req uuid:=gen_random_uuid();x uuid;
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b1 FROM public.ff_branches WHERE code='cairo' AND active;
 SELECT id INTO STRICT b2 FROM public.ff_branches WHERE code='sam_mall' AND active;
 IF m IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 BEGIN PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b1,'opening',gen_random_uuid(),NULL,gen_random_uuid(),0,'QA','QA opening','QA approval');RAISE EXCEPTION 'disabled gate bypassed';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES('QA-MATERIAL','QA material','raw','QA unit','QA approval') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-CENTRAL','QA central','central',NULL,'QA approval') RETURNING id INTO w1;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-BRANCH1','QA branch 1','branch',b1,'QA approval') RETURNING id INTO w2;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-BRANCH2','QA branch 2','branch',b2,'QA approval') RETURNING id INTO w3;
 x:=ff_private.ff360_inventory_move_dev(opening_req,NULL,'opening',mat,NULL,w1,100,'QA-OPEN-1','QA explicit opening','QA approval');
 IF x IS DISTINCT FROM ff_private.ff360_inventory_move_dev(opening_req,NULL,'opening',mat,NULL,w1,100,'QA-OPEN-1','QA explicit opening','QA approval') THEN RAISE EXCEPTION 'opening replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b1,'receipt',mat,NULL,w2,20,'QA-PRE-OPEN','QA receipt','QA approval');RAISE EXCEPTION 'implicit opening accepted';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b1,'opening',mat,NULL,w2,10,'QA-OPEN-2','QA explicit opening','QA approval');
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b2,'opening',mat,NULL,w3,0,'QA-OPEN-3','QA explicit zero','QA approval');
 transfer_id:=ff_private.ff360_inventory_move_dev(req,NULL,'transfer',mat,w1,w2,30,'QA-TRANSFER','QA confirmed transfer','QA approval');
 IF transfer_id IS DISTINCT FROM ff_private.ff360_inventory_move_dev(req,NULL,'transfer',mat,w1,w2,30,'QA-TRANSFER','QA confirmed transfer','QA approval') OR (SELECT sum(signed_quantity) FROM ff_private.ff360_inventory_effects WHERE movement_id=transfer_id)<>0 OR (SELECT count(*) FROM ff_private.ff360_inventory_effects WHERE movement_id=transfer_id)<>2 THEN RAISE EXCEPTION 'transfer conservation or replay failed';END IF;
 BEGIN PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),NULL,'transfer',mat,w1,w2,30,'QA-TRANSFER','QA confirmed transfer','QA approval');RAISE EXCEPTION 'duplicate transfer source accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b2,'issue',mat,w2,NULL,1,'QA-WRONG-BRANCH','QA issue','QA approval');RAISE EXCEPTION 'cross branch issue accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),NULL,'transfer',mat,w1,w2,71,'QA-INSUFF','QA transfer','QA approval');RAISE EXCEPTION 'negative stock accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),NULL,'issue',mat,w1,NULL,5,'QA-ISSUE','QA issue','QA approval');
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),NULL,'receipt',mat,NULL,w1,20,'QA-RECEIPT-LINE','QA receipt','QA approval');
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b1,'waste',mat,w2,NULL,2,'QA-WASTE','QA damaged material','QA approval');
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b2,'adjustment',mat,NULL,w3,1,'QA-COUNT','QA count increase','QA approval');
 IF (SELECT quantity FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w1 AND material_id=mat)<>85 OR (SELECT quantity FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w2 AND material_id=mat)<>38 OR (SELECT quantity FROM ff_private.ff360_inventory_balances WHERE warehouse_id=w3 AND material_id=mat)<>1 OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_reconciliation WHERE NOT consistent) THEN RAISE EXCEPTION 'stock reconciliation failed';END IF;
 BEGIN UPDATE ff_private.ff360_inventory_movements SET quantity=1 WHERE id=transfer_id;RAISE EXCEPTION 'historic movement mutable';EXCEPTION WHEN SQLSTATE '55000' THEN NULL;END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback stock fixtures';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_warehouses) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_balances) THEN RAISE EXCEPTION 'stock fixture residue';END IF;
END $qa$;
COMMIT;