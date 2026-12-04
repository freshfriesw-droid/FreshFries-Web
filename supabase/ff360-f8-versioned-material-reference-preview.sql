-- Applied migration 20261204064704
-- F8/F11: versioned, read-only Knowledge Hub material reference preview.
-- No operational material registration, price, quantity, opening, grant, or gate change.
CREATE FUNCTION ff_private.ff360_material_reference_snapshot_valid(p jsonb)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
DECLARE r jsonb; u jsonb; codes text[]:='{}'; units text[]; total int; approved int; pending int; excluded int;
BEGIN
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR p-ARRAY['schema_version','source','mode','total','approved','pending','excluded','cards'] <> '{}'::jsonb
 OR p->'schema_version' IS DISTINCT FROM '1'::jsonb OR p->>'source' IS DISTINCT FROM 'Fresh Fries Knowledge Hub'
 OR p->>'mode' IS DISTINCT FROM 'reference_preview_only' OR jsonb_typeof(p->'cards') IS DISTINCT FROM 'array' THEN RETURN false;END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['total','approved','pending','excluded']) k WHERE jsonb_typeof(p->k) IS DISTINCT FROM 'number' OR p->>k !~ '^[0-9]{1,4}$') THEN RETURN false;END IF;
 total:=(p->>'total')::int;approved:=(p->>'approved')::int;pending:=(p->>'pending')::int;excluded:=(p->>'excluded')::int;
 IF total<>approved+pending+excluded OR total NOT BETWEEN 1 AND 1000 OR jsonb_array_length(p->'cards')<>approved THEN RETURN false;END IF;
 FOR r IN SELECT value FROM jsonb_array_elements(p->'cards') LOOP
  IF jsonb_typeof(r) IS DISTINCT FROM 'object' OR r-ARRAY['code','name','base_unit','dimension','decision','source_version','source_record','units'] <> '{}'::jsonb
  OR jsonb_typeof(r->'code') IS DISTINCT FROM 'string' OR r->>'code' !~ '^FF-MAT-[0-9]{3}$' OR r->>'code'=ANY(codes)
  OR jsonb_typeof(r->'name') IS DISTINCT FROM 'string' OR length(btrim(r->>'name')) NOT BETWEEN 1 AND 150
  OR jsonb_typeof(r->'base_unit') IS DISTINCT FROM 'string' OR length(btrim(r->>'base_unit')) NOT BETWEEN 1 AND 40
  OR coalesce(r->>'dimension','') NOT IN ('وزن','عدد','حجم')
  OR EXISTS(SELECT 1 FROM unnest(ARRAY['decision','source_version','source_record']) k WHERE jsonb_typeof(r->k) IS DISTINCT FROM 'number' OR r->>k !~ '^[1-9][0-9]{0,14}$')
  OR jsonb_typeof(r->'units') IS DISTINCT FROM 'array' THEN RETURN false;END IF;
  IF jsonb_array_length(r->'units') NOT BETWEEN 1 AND 20 THEN RETURN false;END IF;
  codes:=array_append(codes,r->>'code');units:='{}';
  FOR u IN SELECT value FROM jsonb_array_elements(r->'units') LOOP
   IF jsonb_typeof(u) IS DISTINCT FROM 'object' OR u-ARRAY['unit','factor','mode','weight_basis'] <> '{}'::jsonb
   OR jsonb_typeof(u->'unit') IS DISTINCT FROM 'string' OR length(btrim(u->>'unit')) NOT BETWEEN 1 AND 40 OR u->>'unit'=ANY(units)
   OR coalesce(u->>'mode','') NOT IN ('fixed','measured_count','measured_quantity')
   OR coalesce(jsonb_typeof(u->'weight_basis'),'') NOT IN ('null','string') THEN RETURN false;END IF;
   IF u->>'mode'='fixed' THEN
    IF jsonb_typeof(u->'factor') IS DISTINCT FROM 'number' OR (u->>'factor')::numeric<=0 OR (u->>'factor')::numeric>100000000000 OR (u->>'unit'=r->>'base_unit' AND (u->>'factor')::numeric<>1) THEN RETURN false;END IF;
   ELSE
    IF u->'factor' IS DISTINCT FROM 'null'::jsonb OR u->>'unit'=r->>'base_unit' OR (u->>'mode'='measured_count') IS DISTINCT FROM (r->>'dimension'='عدد') THEN RETURN false;END IF;
   END IF;
   units:=array_append(units,u->>'unit');
  END LOOP;
 END LOOP;
 RETURN true;
EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN RETURN false;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_material_reference_snapshot_valid(jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE TABLE ff_private.ff360_material_reference_snapshots (
 source_hash text PRIMARY KEY CHECK(source_hash ~ '^[0-9a-f]{64}$'),
 source_at timestamptz NOT NULL,
 snapshot jsonb NOT NULL CHECK(ff_private.ff360_material_reference_snapshot_valid(snapshot)),
 imported_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT ff360_material_reference_digest CHECK(source_hash=encode(extensions.digest(snapshot::text,'sha256'),'hex'))
);
ALTER TABLE ff_private.ff360_material_reference_snapshots ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_material_reference_snapshots FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_institutional_dev_status(p_branch uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE result jsonb; gl_enabled boolean; inv_enabled boolean;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RETURN NULL;END IF;
 SELECT enabled INTO gl_enabled FROM ff_private.ff360_gl_dev_gate WHERE singleton;
 SELECT enabled INTO inv_enabled FROM ff_private.ff360_inventory_dev_gate WHERE singleton;
 IF gl_enabled IS NULL OR inv_enabled IS NULL THEN RETURN NULL;END IF;
 WITH branches AS MATERIALIZED(SELECT id FROM public.ff_branches WHERE ff_private.ff360_is_operating_branch(id) AND (p_branch IS NULL OR id=p_branch)),
 warehouses AS MATERIALIZED(SELECT w.id FROM ff_private.ff360_inventory_warehouses w WHERE (w.branch_id IS NULL AND p_branch IS NULL AND w.warehouse_kind='central') OR w.branch_id IN (SELECT id FROM branches)),
 journals AS MATERIALIZED(SELECT e.id,e.sealed FROM ff_private.ff360_gl_entries e JOIN branches b ON b.id=e.branch_id),
 movements AS MATERIALIZED(SELECT m.id FROM ff_private.ff360_inventory_movements m WHERE m.from_warehouse_id IN(SELECT id FROM warehouses) OR m.to_warehouse_id IN(SELECT id FROM warehouses)),
 purchases AS MATERIALIZED(SELECT o.id FROM ff_private.ff360_purchase_orders o WHERE o.warehouse_id IN(SELECT id FROM warehouses)),
 purchase_lines AS MATERIALIZED(SELECT l.id FROM ff_private.ff360_purchase_order_lines l JOIN purchases o ON o.id=l.order_id),
 dispatches AS MATERIALIZED(SELECT d.id FROM ff_private.ff360_stock_dispatches d WHERE d.from_warehouse_id IN(SELECT id FROM warehouses) OR d.to_warehouse_id IN(SELECT id FROM warehouses)),
 matched AS MATERIALIZED(SELECT m.id FROM ff_private.ff360_purchase_invoice_matches m WHERE m.sealed AND ((m.branch_id IS NULL AND p_branch IS NULL) OR m.branch_id IN (SELECT id FROM branches)))
 SELECT jsonb_build_object('schema_version',1,'mode','development_readiness_only','scope','operating_branches_plus_central_when_global','branch_id',p_branch,'as_of',statement_timestamp(),'commercial_activation',false,
 'accounting',jsonb_build_object('gate_enabled',gl_enabled,'accounts',CASE WHEN p_branch IS NULL THEN (SELECT count(*) FROM ff_private.ff360_gl_accounts) ELSE NULL END,'entries',(SELECT count(*) FROM journals),'sealed_entries',(SELECT count(*) FROM journals WHERE sealed),'lines',(SELECT count(*) FROM ff_private.ff360_gl_lines l JOIN journals j ON j.id=l.entry_id)),
 'inventory',jsonb_build_object('gate_enabled',inv_enabled,'materials',CASE WHEN p_branch IS NULL THEN (SELECT count(*) FROM ff_private.ff360_inventory_materials) ELSE NULL END,'warehouses',(SELECT count(*) FROM warehouses),'movements',(SELECT count(*) FROM movements),'balance_rows',(SELECT count(*) FROM ff_private.ff360_inventory_balances b JOIN warehouses w ON w.id=b.warehouse_id),'drifts',(SELECT count(*) FROM ff_private.ff360_inventory_reconciliation r JOIN warehouses w ON w.id=r.warehouse_id WHERE NOT r.consistent),'dispatches',(SELECT count(*) FROM dispatches),'in_transit',(SELECT count(*) FROM ff_private.ff360_stock_in_transit t JOIN dispatches d ON d.id=t.id),'confirmed_transfers',(SELECT count(*) FROM ff_private.ff360_stock_dispatch_receipts r JOIN dispatches d ON d.id=r.dispatch_id)),
 'purchases',jsonb_build_object('supplier_refs',CASE WHEN p_branch IS NULL THEN (SELECT count(*) FROM ff_private.ff360_purchase_supplier_refs) ELSE NULL END,'verified_supplier_refs',CASE WHEN p_branch IS NULL THEN (SELECT count(*) FROM ff_private.ff360_purchase_supplier_refs WHERE verified) ELSE NULL END,'orders',(SELECT count(*) FROM purchases),'lines',(SELECT count(*) FROM purchase_lines),'receipts',(SELECT count(*) FROM ff_private.ff360_purchase_receipts r JOIN purchase_lines l ON l.id=r.order_line_id),'matched_invoices',(SELECT count(*) FROM matched),'matched_receipts',(SELECT count(*) FROM ff_private.ff360_purchase_invoice_match_lines l JOIN matched m ON m.id=l.match_id)),
 'hr',CASE WHEN p_branch IS NULL THEN (SELECT jsonb_build_object('scope','global_identity_review_only','candidates',candidates,'verified',verified,'pending',pending,'profile_candidates',profile_candidates,'staff_candidates',staff_candidates) FROM ff_private.ff360_hr_identity_review_status) ELSE NULL END)
 INTO result;
 RETURN result || jsonb_build_object('material_reference_preview',CASE WHEN p_branch IS NULL THEN (SELECT jsonb_build_object('source_at',s.source_at,'source_hash',s.source_hash,'snapshot',s.snapshot) FROM ff_private.ff360_material_reference_snapshots s ORDER BY s.source_at DESC,s.source_hash LIMIT 1) ELSE NULL END);
END $function$
;
DO $qa$
DECLARE p jsonb:='{"schema_version":1,"source":"Fresh Fries Knowledge Hub","mode":"reference_preview_only","total":2,"approved":1,"pending":1,"excluded":0,"cards":[{"code":"FF-MAT-999","name":"QA fixture","base_unit":"piece","dimension":"عدد","decision":1,"source_version":1,"source_record":1,"units":[{"unit":"carton","factor":null,"mode":"measured_count","weight_basis":null}]}]}'::jsonb;
BEGIN
 IF NOT ff_private.ff360_material_reference_snapshot_valid(p) THEN RAISE EXCEPTION 'valid preview rejected';END IF;
 IF ff_private.ff360_material_reference_snapshot_valid(jsonb_set(p,'{approved}','2')) THEN RAISE EXCEPTION 'inconsistent counts accepted';END IF;
 IF ff_private.ff360_material_reference_snapshot_valid(jsonb_set(p,'{cards,0,units,0,factor}','8')) THEN RAISE EXCEPTION 'invented measured factor accepted';END IF;
 IF ff_private.ff360_material_reference_snapshot_valid(jsonb_set(p,'{cards,0,price}','100')) THEN RAISE EXCEPTION 'extra field accepted';END IF;
 IF ff_private.ff360_material_reference_snapshot_valid(jsonb_set(p,'{cards,0,source_version}','null')) THEN RAISE EXCEPTION 'missing version accepted';END IF;
 IF has_table_privilege('anon','ff_private.ff360_material_reference_snapshots','SELECT') OR has_table_privilege('authenticated','ff_private.ff360_material_reference_snapshots','SELECT') OR has_table_privilege('service_role','ff_private.ff360_material_reference_snapshots','SELECT') THEN RAISE EXCEPTION 'client grant';END IF;
 IF ff_private.ff360_institutional_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'unbound manager context leaked';END IF;
END $qa$;

