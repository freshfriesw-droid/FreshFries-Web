-- F8: inventory opening preview regression. All synthetic master rows are rolled back.
DO $qa$
DECLARE
 before_w bigint; before_m bigint; before_b bigint; before_mv bigint;
 suffix text:=upper(substr(replace(gen_random_uuid()::text,'-',''),1,12));
 wc text; mc text; central_code text; branch_code_value text; bid uuid;
 base jsonb; f jsonb; result jsonb; r record; passed int:=0; day_now date:=public.ff_business_date(now());
BEGIN
 SELECT count(*) INTO before_w FROM ff_private.ff360_inventory_warehouses;
 SELECT count(*) INTO before_m FROM ff_private.ff360_inventory_materials;
 SELECT count(*) INTO before_b FROM ff_private.ff360_inventory_balances;
 SELECT count(*) INTO before_mv FROM ff_private.ff360_inventory_movements;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'inventory gate must remain closed'; END IF;
 mc:='QA-M-'||suffix; central_code:='QA-C-'||suffix;
 BEGIN
  INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,active,approval_ref)
  VALUES(mc,'SYNTHETIC QA ONLY','raw','kg',true,'QA FIXTURE ONLY - rollback');
  INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,active,approval_ref)
  VALUES(central_code,'SYNTHETIC QA ONLY','central',NULL,true,'QA FIXTURE ONLY - rollback');
  FOREACH branch_code_value IN ARRAY ARRAY['cairo','sam_mall','khamseen'] LOOP
   SELECT b.id INTO STRICT bid FROM public.ff_branches b WHERE b.code=branch_code_value AND b.active;
   wc:='QA-W-'||upper(replace(branch_code_value,'_','-'))||'-'||suffix;
   INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,active,approval_ref)
   VALUES(wc,'SYNTHETIC QA ONLY','branch',bid,true,'QA FIXTURE ONLY - rollback');
   base:=jsonb_build_object('branch_code',branch_code_value,'business_date',day_now::text,'evidence_ref','synthetic fixture only','lines',jsonb_build_array(jsonb_build_object('warehouse_code',wc,'material_code',mc,'base_unit','kg','quantity',1.125,'source_ref','QA-'||gen_random_uuid()::text)));
   result:=ff_private.ff360_inventory_opening_import_preview(base);
   IF result->>'status' IS DISTINCT FROM 'ready_for_review' OR result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR result->'requires_approval' IS DISTINCT FROM 'true'::jsonb OR result->'valuation_in_scope' IS DISTINCT FROM 'false'::jsonb THEN RAISE EXCEPTION 'branch fixture failed %: %',branch_code_value,result; END IF;
   passed:=passed+1;
  END LOOP;
  f:=jsonb_set(jsonb_set(base,'{branch_code}','null'),'{lines,0,warehouse_code}',to_jsonb(central_code));
  result:=ff_private.ff360_inventory_opening_import_preview(f);
  IF result->>'status' IS DISTINCT FROM 'ready_for_review' OR result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb THEN RAISE EXCEPTION 'central fixture failed %',result; END IF;
  passed:=passed+1;
  result:=ff_private.ff360_inventory_opening_import_preview(jsonb_set(base,'{lines,0,quantity}','0'));
  IF result->>'status' IS DISTINCT FROM 'ready_for_review' OR result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb THEN RAISE EXCEPTION 'zero count fixture failed %',result; END IF;
  passed:=passed+1;
  FOR r IN SELECT * FROM (VALUES
    ('negative',jsonb_set(base,'{lines,0,quantity}','-1'),'invalid','invalid_quantity_or_unit'),
    ('excess-precision',jsonb_set(base,'{lines,0,quantity}','0.0000001'),'invalid','invalid_quantity_or_unit'),
    ('numeric-string',jsonb_set(base,'{lines,0,quantity}','"1"'),'invalid','invalid_line_shape'),
    ('unit-mismatch',jsonb_set(base,'{lines,0,base_unit}','"carton"'),'blocked','base_unit_mismatch'),
    ('cross-branch',jsonb_set(base,'{branch_code}','"cairo"'),'blocked','warehouse_outside_scope'),
    ('central-under-branch',jsonb_set(base,'{lines,0,warehouse_code}',to_jsonb(central_code)),'blocked','warehouse_outside_scope'),
    ('missing-material',jsonb_set(base,'{lines,0,material_code}',to_jsonb('QA-MISSING-'||suffix)),'blocked','active_material_missing'),
    ('missing-warehouse',jsonb_set(base,'{lines,0,warehouse_code}',to_jsonb('QA-MISSING-'||suffix)),'blocked','active_warehouse_missing'),
    ('duplicate-pair',jsonb_set(base,'{lines}',jsonb_build_array(base#>'{lines,0}',jsonb_set(base#>'{lines,0}','{source_ref}',to_jsonb('QA-DUP-'||suffix)))),'invalid','duplicate_warehouse_material'),
    ('duplicate-source',jsonb_set(base,'{lines}',jsonb_build_array(base#>'{lines,0}',jsonb_set(base#>'{lines,0}','{material_code}',to_jsonb('QA-MISSING-'||suffix)))),'invalid','duplicate_source_ref'),
    ('reserved-source',jsonb_set(base,'{lines,0,source_ref}','"COUNT:fixture"'),'invalid','invalid_source_ref'),
    ('no-evidence',jsonb_set(base,'{evidence_ref}','""'),'invalid','missing_evidence_reference'),
    ('invalid-date',jsonb_set(base,'{business_date}','"2026-02-31"'),'invalid','invalid_business_date'),
    ('historic-cutoff',jsonb_set(base,'{business_date}',to_jsonb((day_now-1)::text)),'blocked','cutoff_requires_reconciliation'),
    ('future-cutoff',jsonb_set(base,'{business_date}',to_jsonb((day_now+1)::text)),'invalid','invalid_business_date'),
    ('extra-field',base||'{"unit_cost":123}'::jsonb,'invalid','invalid_envelope'),
    ('missing-scope',base-'branch_code','invalid','invalid_envelope'),
    ('unknown-scope',jsonb_set(base,'{branch_code}','"unknown"'),'invalid','unknown_operating_branch'),
    ('empty-lines',jsonb_set(base,'{lines}','[]'),'invalid','invalid_line_count')
  ) AS t(test_name,fixture,expected_status,expected_issue) LOOP
   result:=ff_private.ff360_inventory_opening_import_preview(r.fixture);
   IF result->>'status' IS DISTINCT FROM r.expected_status OR result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(result->'issues') x(v) WHERE x.v=to_jsonb(r.expected_issue) OR x.v->>'code'=r.expected_issue) THEN RAISE EXCEPTION 'FAIL %: %',r.test_name,result; END IF;
   passed:=passed+1;
  END LOOP;
  UPDATE ff_private.ff360_inventory_materials SET active=false WHERE material_code=mc;
  result:=ff_private.ff360_inventory_opening_import_preview(base);
  IF result->>'status' IS DISTINCT FROM 'blocked' OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(result->'issues') x(v) WHERE x.v->>'code'='active_material_missing') THEN RAISE EXCEPTION 'inactive material fixture failed'; END IF;
  passed:=passed+1;
  RAISE EXCEPTION USING ERRCODE='PZ001',MESSAGE='intentional rollback of inventory preview fixtures';
 EXCEPTION WHEN SQLSTATE 'PZ001' THEN
  IF SQLERRM IS DISTINCT FROM 'intentional rollback of inventory preview fixtures' OR passed<>25 THEN RAISE EXCEPTION 'unexpected rollback marker or count: %',passed; END IF;
 END;
 IF (SELECT count(*) FROM ff_private.ff360_inventory_warehouses)<>before_w OR (SELECT count(*) FROM ff_private.ff360_inventory_materials)<>before_m OR (SELECT count(*) FROM ff_private.ff360_inventory_balances)<>before_b OR (SELECT count(*) FROM ff_private.ff360_inventory_movements)<>before_mv OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'fixture residue or gate change'; END IF;
END; $qa$;
SELECT 'PASS' result,25 fixture_checks,(SELECT count(*) FROM ff_private.ff360_inventory_warehouses) warehouses,(SELECT count(*) FROM ff_private.ff360_inventory_materials) materials,(SELECT count(*) FROM ff_private.ff360_inventory_balances) balances,(SELECT count(*) FROM ff_private.ff360_inventory_movements) movements,(SELECT enabled FROM ff_private.ff360_inventory_dev_gate) inventory_gate;
