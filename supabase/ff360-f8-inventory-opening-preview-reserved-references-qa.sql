-- F8 reserved-source regression: no fixture rows, no gate activation.
DO $qa$
DECLARE prefix text; p jsonb; r jsonb; passed int:=0;
BEGIN
 p:=jsonb_build_object('branch_code','cairo','business_date',public.ff_business_date(now())::text,'evidence_ref','synthetic QA only','lines',jsonb_build_array(jsonb_build_object('warehouse_code','QA-NONEXISTENT-W','material_code','QA-NONEXISTENT-M','base_unit','kg','quantity',1,'source_ref','QA-OPENING')));
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_warehouses WHERE warehouse_code='QA-NONEXISTENT-W') OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE material_code='QA-NONEXISTENT-M') THEN RAISE EXCEPTION 'fixture collision'; END IF;
 FOREACH prefix IN ARRAY ARRAY['COUNT:','PO-RECEIPT:','TRANSIT-DISPATCH:','TRANSIT-RECEIVE:'] LOOP
  r:=ff_private.ff360_inventory_opening_import_preview(jsonb_set(p,'{lines,0,source_ref}',to_jsonb(prefix||'fixture')));
  IF r->>'status' IS DISTINCT FROM 'invalid' OR r->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r->'issues') x(v) WHERE v->>'code'='invalid_source_ref') THEN RAISE EXCEPTION 'reserved reference accepted: %',prefix; END IF;
  passed:=passed+1;
 END LOOP;
 r:=ff_private.ff360_inventory_opening_import_preview(p);
 IF r->>'status' IS DISTINCT FROM 'blocked' OR r->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r->'issues') x(v) WHERE v->>'code'='active_material_missing') THEN RAISE EXCEPTION 'normal reference regression'; END IF;
 passed:=passed+1;
 IF passed<>5 OR has_function_privilege('anon','ff_private.ff360_inventory_opening_import_preview(jsonb)','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_inventory_opening_import_preview(jsonb)','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_inventory_opening_import_preview(jsonb)','EXECUTE') OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'unexpected access or gate change'; END IF;
END; $qa$;
SELECT 'PASS' result,5 fixture_checks,(SELECT count(*) FROM ff_private.ff360_inventory_movements) movements,(SELECT count(*) FROM ff_private.ff360_inventory_balances) balances;
