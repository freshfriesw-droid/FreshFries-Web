-- F8: private read-only inventory opening count preview.
-- One branch or explicit null for central warehouses. Registered base units only.
-- No conversion, valuation, approval, stock movement or gate change.
CREATE FUNCTION ff_private.ff360_inventory_opening_import_preview(p jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO ''
AS $fn$
DECLARE
 issues jsonb:='[]'; blockers jsonb:='[]';
 item jsonb; idx int:=0; n int; scope_id uuid; cutoff date; day_now date:=public.ff_business_date(now());
 wc text; mc text; u text; ref_value text; qty numeric; pair_key text;
 pairs text[]:=ARRAY[]::text[]; refs text[]:=ARRAY[]::text[];
 wid uuid; wbranch uuid; wkind text; mid uuid; munit text; expected_kind text;
BEGIN
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR octet_length(p::text)>100000
 OR p-ARRAY['branch_code','business_date','evidence_ref','lines']<>'{}'::jsonb
 OR NOT (p?'branch_code') OR jsonb_typeof(p->'branch_code') NOT IN ('string','null')
 OR jsonb_typeof(p->'business_date') IS DISTINCT FROM 'string'
 OR jsonb_typeof(p->'evidence_ref') IS DISTINCT FROM 'string'
 OR jsonb_typeof(p->'lines') IS DISTINCT FROM 'array' THEN
  RETURN jsonb_build_object('status','invalid','issues',jsonb_build_array('invalid_envelope'),'posting_allowed',false);
 END IF;
 n:=jsonb_array_length(p->'lines');
 IF n NOT BETWEEN 1 AND 100 THEN RETURN jsonb_build_object('status','invalid','issues',jsonb_build_array('invalid_line_count'),'posting_allowed',false); END IF;
 IF p->>'business_date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN issues:=issues||jsonb_build_array('invalid_business_date');
 ELSE
  BEGIN
   cutoff:=(p->>'business_date')::date;
   IF cutoff>day_now THEN issues:=issues||jsonb_build_array('invalid_business_date');
   ELSIF cutoff<>day_now THEN blockers:=blockers||jsonb_build_array('cutoff_requires_reconciliation'); END IF;
  EXCEPTION WHEN datetime_field_overflow OR invalid_datetime_format THEN issues:=issues||jsonb_build_array('invalid_business_date'); END;
 END IF;
 IF length(btrim(p->>'evidence_ref')) NOT BETWEEN 5 AND 300 THEN issues:=issues||jsonb_build_array('missing_evidence_reference'); END IF;
 expected_kind:='central';
 IF jsonb_typeof(p->'branch_code')='string' THEN
  expected_kind:='branch';
  SELECT b.id INTO scope_id FROM public.ff_branches b WHERE b.code=p->>'branch_code' AND b.active AND b.code IN ('cairo','sam_mall','khamseen');
  IF scope_id IS NULL THEN issues:=issues||jsonb_build_array('unknown_operating_branch'); END IF;
 END IF;
 IF jsonb_array_length(issues)>0 THEN RETURN jsonb_build_object('status','invalid','issues',issues,'posting_allowed',false); END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(p->'lines') LOOP
  idx:=idx+1;
  IF jsonb_typeof(item) IS DISTINCT FROM 'object' OR item-ARRAY['warehouse_code','material_code','base_unit','quantity','source_ref']<>'{}'::jsonb
  OR jsonb_typeof(item->'warehouse_code') IS DISTINCT FROM 'string'
  OR jsonb_typeof(item->'material_code') IS DISTINCT FROM 'string'
  OR jsonb_typeof(item->'base_unit') IS DISTINCT FROM 'string'
  OR jsonb_typeof(item->'quantity') IS DISTINCT FROM 'number'
  OR jsonb_typeof(item->'source_ref') IS DISTINCT FROM 'string'
  OR item->>'warehouse_code' !~ '^[A-Z0-9][A-Z0-9._-]{1,59}$'
  OR item->>'material_code' !~ '^[A-Z0-9][A-Z0-9._-]{1,59}$' THEN
   issues:=issues||jsonb_build_array(jsonb_build_object('line',idx,'code','invalid_line_shape')); CONTINUE;
  END IF;
  wc:=item->>'warehouse_code'; mc:=item->>'material_code'; u:=item->>'base_unit'; ref_value:=item->>'source_ref'; qty:=(item->>'quantity')::numeric;
  IF qty NOT BETWEEN 0 AND 100000000000 OR qty<>round(qty,6) OR length(btrim(u)) NOT BETWEEN 1 AND 40 OR u<>btrim(u) THEN issues:=issues||jsonb_build_array(jsonb_build_object('line',idx,'code','invalid_quantity_or_unit')); CONTINUE; END IF;
  IF length(ref_value) NOT BETWEEN 1 AND 160 OR ref_value<>btrim(ref_value) OR ref_value LIKE 'COUNT:%' THEN issues:=issues||jsonb_build_array(jsonb_build_object('line',idx,'code','invalid_source_ref')); CONTINUE; END IF;
  pair_key:=wc||':'||mc;
  IF pair_key=ANY(pairs) THEN issues:=issues||jsonb_build_array(jsonb_build_object('line',idx,'code','duplicate_warehouse_material')); ELSE pairs:=array_append(pairs,pair_key); END IF;
  IF ref_value=ANY(refs) THEN issues:=issues||jsonb_build_array(jsonb_build_object('line',idx,'code','duplicate_source_ref')); ELSE refs:=array_append(refs,ref_value); END IF;
  SELECT w.id,w.branch_id,w.warehouse_kind INTO wid,wbranch,wkind FROM ff_private.ff360_inventory_warehouses w WHERE w.warehouse_code=wc AND w.active;
  IF wid IS NULL THEN blockers:=blockers||jsonb_build_array(jsonb_build_object('line',idx,'code','active_warehouse_missing'));
  ELSIF wbranch IS DISTINCT FROM scope_id OR wkind IS DISTINCT FROM expected_kind THEN blockers:=blockers||jsonb_build_array(jsonb_build_object('line',idx,'code','warehouse_outside_scope')); END IF;
  SELECT m.id,m.base_unit INTO mid,munit FROM ff_private.ff360_inventory_materials m WHERE m.material_code=mc AND m.active;
  IF mid IS NULL THEN blockers:=blockers||jsonb_build_array(jsonb_build_object('line',idx,'code','active_material_missing'));
  ELSIF munit IS DISTINCT FROM u THEN blockers:=blockers||jsonb_build_array(jsonb_build_object('line',idx,'code','base_unit_mismatch')); END IF;
  IF wid IS NOT NULL AND mid IS NOT NULL AND EXISTS(SELECT 1 FROM ff_private.ff360_inventory_balances b WHERE b.warehouse_id=wid AND b.material_id=mid) THEN blockers:=blockers||jsonb_build_array(jsonb_build_object('line',idx,'code','opening_already_recorded')); END IF;
  IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements m WHERE m.movement_kind='opening' AND m.source_ref=ref_value) THEN blockers:=blockers||jsonb_build_array(jsonb_build_object('line',idx,'code','source_ref_already_used')); END IF;
 END LOOP;
 RETURN jsonb_build_object('status',CASE WHEN jsonb_array_length(issues)>0 THEN 'invalid' WHEN jsonb_array_length(blockers)>0 THEN 'blocked' ELSE 'ready_for_review' END,
 'issues',issues||blockers,'line_count',n,'posting_allowed',false,'requires_approval',true,'valuation_in_scope',false);
END; $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_inventory_opening_import_preview(jsonb) FROM PUBLIC, anon, authenticated, service_role;
DO $verify$
BEGIN
 IF has_function_privilege('anon','ff_private.ff360_inventory_opening_import_preview(jsonb)','EXECUTE')
 OR has_function_privilege('authenticated','ff_private.ff360_inventory_opening_import_preview(jsonb)','EXECUTE')
 OR has_function_privilege('service_role','ff_private.ff360_inventory_opening_import_preview(jsonb)','EXECUTE') THEN RAISE EXCEPTION 'private preview exposed'; END IF;
END; $verify$;
