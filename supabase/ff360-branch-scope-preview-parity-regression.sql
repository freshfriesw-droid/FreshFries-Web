BEGIN;
DO $qa$
DECLARE b record; unknown_id uuid:=gen_random_uuid(); unknown_code text:='qa-ff360-'||unknown_id::text; day_text text:=public.ff_business_date(now())::text; gl jsonb; inv jsonb; w jsonb; result jsonb; n integer:=0;
BEGIN
 IF EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'posting gates must be closed';END IF;
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'QA requires unbound connection';END IF;
 IF ff_private.ff360_center_auxiliary(NULL) IS NOT NULL THEN RAISE EXCEPTION 'auxiliary read allowed without session';END IF;
 INSERT INTO public.ff_branches(id,code,name,active) VALUES(unknown_id,unknown_code,'QA isolated branch',true);
 gl:=jsonb_build_object('business_date',day_text,'manual_ref','QA-'||unknown_id::text,'evidence_ref','synthetic rollback fixture','lines',jsonb_build_array(jsonb_build_object('account_code','QA-NOT-REGISTERED-A','debit',1,'credit',0),jsonb_build_object('account_code','QA-NOT-REGISTERED-B','debit',0,'credit',1)));
 inv:=jsonb_build_object('business_date',day_text,'evidence_ref','synthetic rollback fixture','lines',jsonb_build_array(jsonb_build_object('warehouse_code','QA-NOT-REGISTERED-W','material_code','QA-NOT-REGISTERED-M','base_unit','kg','quantity',1,'source_ref','QA-'||unknown_id::text)));
 w:=jsonb_build_object('code','QA-NOT-REGISTERED-W','name','QA isolated warehouse');
 FOR b IN SELECT id,code,ff_private.ff360_is_operating_branch(id) allowed FROM public.ff_branches LOOP
  result:=ff_private.ff360_gl_opening_import_preview(gl||jsonb_build_object('branch_code',b.code));
  IF result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR ((result->'issues') ? 'unknown_operating_branch') IS DISTINCT FROM NOT b.allowed THEN RAISE EXCEPTION 'GL scope mismatch';END IF;
  result:=ff_private.ff360_inventory_opening_import_preview(inv||jsonb_build_object('branch_code',b.code));
  IF result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR ((result->'issues') ? 'unknown_operating_branch') IS DISTINCT FROM NOT b.allowed THEN RAISE EXCEPTION 'inventory scope mismatch';END IF;
  IF b.allowed THEN
   result:=ff_private.ff360_structural_master_intake_preview('warehouse',jsonb_build_array(w||jsonb_build_object('scope_code',b.code)));
   IF result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR result->'registration_allowed' IS DISTINCT FROM 'false'::jsonb OR result#>>'{rows,0,scope_code}' IS DISTINCT FROM b.code THEN RAISE EXCEPTION 'warehouse scope mismatch';END IF;
  ELSE
   BEGIN PERFORM ff_private.ff360_structural_master_intake_preview('warehouse',jsonb_build_array(w||jsonb_build_object('scope_code',b.code)));RAISE EXCEPTION 'warehouse unapproved branch admitted';EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
  END IF;
  n:=n+1;
 END LOOP;
 result:=ff_private.ff360_structural_master_intake_preview('warehouse',jsonb_build_array(w||jsonb_build_object('scope_code','central')));
 IF result#>>'{rows,0,warehouse_kind}' IS DISTINCT FROM 'central' OR result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb THEN RAISE EXCEPTION 'central scope mismatch';END IF;
 IF n<2 THEN RAISE EXCEPTION 'insufficient branch fixtures';END IF;
END $qa$;
ROLLBACK;
