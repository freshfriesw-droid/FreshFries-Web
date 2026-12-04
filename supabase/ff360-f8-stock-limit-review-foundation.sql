-- Applied migration 20261204073407
-- F8/FIN-02 decision 39: explicit stock limits, no assumed values and no auto adjustment.
-- Private development-only, no actual configuration or operational movement, no new grant.
CREATE TABLE ff_private.ff360_inventory_limit_revisions (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 warehouse_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_warehouses(id),
 material_id uuid NOT NULL REFERENCES ff_private.ff360_inventory_materials(id),
 scope_branch_id uuid REFERENCES public.ff_branches(id),
 unit_snapshot text NOT NULL CHECK(length(btrim(unit_snapshot)) BETWEEN 1 AND 40),
 minimum_quantity numeric NOT NULL CHECK(minimum_quantity BETWEEN 0 AND 100000000000 AND minimum_quantity::text NOT IN ('NaN','Infinity','-Infinity') AND minimum_quantity=round(minimum_quantity,6)),
 maximum_quantity numeric NOT NULL CHECK(maximum_quantity BETWEEN 0 AND 100000000000 AND maximum_quantity::text NOT IN ('NaN','Infinity','-Infinity') AND maximum_quantity=round(maximum_quantity,6)),
 CONSTRAINT ff360_stock_limit_order CHECK(maximum_quantity>=minimum_quantity),
 source_ref text NOT NULL CHECK(length(btrim(source_ref)) BETWEEN 5 AND 300),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 5 AND 300),
 recorded_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 supersedes uuid UNIQUE REFERENCES ff_private.ff360_inventory_limit_revisions(id),
 environment text NOT NULL DEFAULT 'development' CHECK(environment='development')
);
CREATE UNIQUE INDEX ff360_inventory_limit_initial ON ff_private.ff360_inventory_limit_revisions(warehouse_id,material_id) WHERE supersedes IS NULL;
ALTER TABLE ff_private.ff360_inventory_limit_revisions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_inventory_limit_revisions FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_inventory_limit_revision_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE m ff_private.ff360_inventory_materials%ROWTYPE;w ff_private.ff360_inventory_warehouses%ROWTYPE;prior ff_private.ff360_inventory_limit_revisions%ROWTYPE;
BEGIN
 IF NOT ff_private.ff360_manager_context(NEW.scope_branch_id) OR NEW.recorded_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'inventory limit manager scope required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE singleton AND enabled AND acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'inventory development gate disabled' USING ERRCODE='55000';END IF;
 SELECT * INTO m FROM ff_private.ff360_inventory_materials WHERE id=NEW.material_id AND active FOR SHARE;
 IF NOT FOUND OR m.base_unit IS DISTINCT FROM NEW.unit_snapshot THEN RAISE EXCEPTION 'active material and matching stock unit required' USING ERRCODE='22023';END IF;
 SELECT * INTO w FROM ff_private.ff360_inventory_warehouses WHERE id=NEW.warehouse_id AND active FOR SHARE;
 IF NOT FOUND OR (w.branch_id IS NOT NULL AND NOT ff_private.ff360_is_operating_branch(w.branch_id)) OR (NEW.scope_branch_id IS NOT NULL AND NEW.scope_branch_id IS DISTINCT FROM w.branch_id) THEN RAISE EXCEPTION 'warehouse outside authorized scope' USING ERRCODE='42501';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-inventory-limit:'||w.id::text||':'||m.id::text,0));
 IF NEW.supersedes IS NOT NULL THEN
  SELECT * INTO prior FROM ff_private.ff360_inventory_limit_revisions WHERE id=NEW.supersedes FOR UPDATE;
  IF NOT FOUND OR ROW(prior.warehouse_id,prior.material_id) IS DISTINCT FROM ROW(NEW.warehouse_id,NEW.material_id) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_limit_revisions WHERE supersedes=prior.id) THEN RAISE EXCEPTION 'limit revision must supersede current same-pair record' USING ERRCODE='22023';END IF;
 END IF;
 NEW.recorded_at:=clock_timestamp();
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_inventory_limit_revision_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_inventory_limit_revision_guard BEFORE INSERT ON ff_private.ff360_inventory_limit_revisions FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_inventory_limit_revision_guard();
CREATE TRIGGER ff360_inventory_limit_immutable BEFORE UPDATE OR DELETE ON ff_private.ff360_inventory_limit_revisions FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_financial_immutable();
CREATE FUNCTION ff_private.ff360_stock_limit_state(p_active boolean,p_material_unit text,p_limit_unit text,p_min numeric,p_max numeric,p_book numeric,p_reconciled boolean)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
SELECT CASE
 WHEN p_active IS DISTINCT FROM true THEN 'inactive_reference'
 WHEN p_min IS NULL OR p_max IS NULL THEN 'not_configured'
 WHEN p_material_unit IS DISTINCT FROM p_limit_unit THEN 'unit_review'
 WHEN p_min::text IN ('NaN','Infinity','-Infinity') OR p_max::text IN ('NaN','Infinity','-Infinity') OR p_min<0 OR p_max<p_min OR p_max>100000000000 OR p_min<>round(p_min,6) OR p_max<>round(p_max,6) THEN 'limit_review'
 WHEN p_book IS NULL THEN 'opening_required'
 WHEN p_reconciled IS DISTINCT FROM true OR p_book::text IN ('NaN','Infinity','-Infinity') OR p_book<0 THEN 'ledger_review'
 WHEN p_book<p_min THEN 'below_minimum'
 WHEN p_book>p_max THEN 'above_maximum'
 ELSE 'within_limits' END
$fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_stock_limit_state(boolean,text,text,numeric,numeric,numeric,boolean) FROM PUBLIC,anon,authenticated,service_role;
CREATE VIEW ff_private.ff360_inventory_limit_review WITH (security_invoker=true) AS
WITH current_limits AS (
 SELECT r.* FROM ff_private.ff360_inventory_limit_revisions r WHERE NOT EXISTS(SELECT 1 FROM ff_private.ff360_inventory_limit_revisions x WHERE x.supersedes=r.id)
), pairs AS (
 SELECT warehouse_id,material_id FROM ff_private.ff360_inventory_balances UNION SELECT warehouse_id,material_id FROM current_limits
)
SELECT p.warehouse_id,p.material_id,w.branch_id,m.base_unit,r.id AS limit_revision_id,r.minimum_quantity,r.maximum_quantity,b.quantity AS book_quantity,b.updated_at AS book_updated_at,
 ff_private.ff360_stock_limit_state(w.active AND m.active,m.base_unit,r.unit_snapshot,r.minimum_quantity,r.maximum_quantity,b.quantity,v.consistent) AS limit_status
FROM pairs p JOIN ff_private.ff360_inventory_warehouses w ON w.id=p.warehouse_id JOIN ff_private.ff360_inventory_materials m ON m.id=p.material_id
LEFT JOIN current_limits r USING(warehouse_id,material_id)
LEFT JOIN ff_private.ff360_inventory_balances b USING(warehouse_id,material_id)
LEFT JOIN ff_private.ff360_inventory_reconciliation v USING(warehouse_id,material_id);
REVOKE ALL ON ff_private.ff360_inventory_limit_review FROM PUBLIC,anon,authenticated,service_role;
-- Unit-level and access-boundary QA. No real employee identity or operational record needed.
DO $qa$
DECLARE hits integer:=0;rejected boolean:=false;rows_before bigint;
BEGIN
 IF ff_private.ff360_stock_limit_state(true,'kg',NULL,NULL,NULL,10,true)<>'not_configured' THEN RAISE EXCEPTION 'missing limits treated as configured';END IF;hits:=hits+1;
 IF ff_private.ff360_stock_limit_state(true,'kg','kg',5,20,NULL,NULL)<>'opening_required' THEN RAISE EXCEPTION 'missing opening treated as zero';END IF;hits:=hits+1;
 IF ff_private.ff360_stock_limit_state(true,'kg','kg',5,20,4,true)<>'below_minimum' THEN RAISE EXCEPTION 'shortage missed';END IF;hits:=hits+1;
 IF ff_private.ff360_stock_limit_state(true,'kg','kg',5,20,21,true)<>'above_maximum' THEN RAISE EXCEPTION 'surplus missed';END IF;hits:=hits+1;
 IF ff_private.ff360_stock_limit_state(true,'kg','kg',5,20,5,true)<>'within_limits' OR ff_private.ff360_stock_limit_state(true,'kg','kg',5,20,20,true)<>'within_limits' OR ff_private.ff360_stock_limit_state(true,'kg','kg',0,0,0,true)<>'within_limits' THEN RAISE EXCEPTION 'inclusive bounds mismatch';END IF;hits:=hits+1;
 IF ff_private.ff360_stock_limit_state(true,'kg','piece',5,20,7,true)<>'unit_review' THEN RAISE EXCEPTION 'unit mismatch hidden';END IF;hits:=hits+1;
 IF ff_private.ff360_stock_limit_state(true,'kg','kg',5,20,7,false)<>'ledger_review' THEN RAISE EXCEPTION 'unreconciled ledger treated as valid';END IF;hits:=hits+1;
 IF ff_private.ff360_stock_limit_state(false,'kg','kg',5,20,7,true)<>'inactive_reference' THEN RAISE EXCEPTION 'inactive reference treated as active';END IF;hits:=hits+1;
 IF ff_private.ff360_stock_limit_state(true,'kg','kg',20,5,7,true)<>'limit_review' OR ff_private.ff360_stock_limit_state(true,'kg','kg','NaN'::numeric,5,7,true)<>'limit_review' THEN RAISE EXCEPTION 'invalid limits accepted';END IF;hits:=hits+1;
 SELECT count(*) INTO rows_before FROM ff_private.ff360_inventory_limit_revisions;
 BEGIN
 INSERT INTO ff_private.ff360_inventory_limit_revisions(warehouse_id,material_id,unit_snapshot,minimum_quantity,maximum_quantity,source_ref,approval_ref,recorded_by) VALUES(gen_random_uuid(),gen_random_uuid(),'kg',5,20,'QA fixture only','QA fixture only',gen_random_uuid());
 EXCEPTION WHEN insufficient_privilege THEN rejected:=true;END;
 IF NOT rejected OR (SELECT count(*) FROM ff_private.ff360_inventory_limit_revisions)<>rows_before THEN RAISE EXCEPTION 'unbound limit write accepted';END IF;hits:=hits+1;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) r WHERE has_table_privilege(r,'ff_private.ff360_inventory_limit_revisions','SELECT,INSERT,UPDATE,DELETE') OR has_table_privilege(r,'ff_private.ff360_inventory_limit_review','SELECT') OR has_function_privilege(r,'ff_private.ff360_stock_limit_state(boolean,text,text,numeric,numeric,numeric,boolean)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client grant';END IF;hits:=hits+1;
 IF hits<>11 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;

