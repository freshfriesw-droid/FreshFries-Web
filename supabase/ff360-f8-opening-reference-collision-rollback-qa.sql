-- F8: existing-opening collision acceptance, database fixtures only.
-- No real account, stock, journal or authorization is retained; no gate is enabled.
-- Privileged SQL fixture construction is NOT a test of an authenticated posting RPC.
DO $qa$
DECLARE
 actor uuid:=gen_random_uuid(); bid uuid; wid uuid; mid uuid; movement uuid; journal uuid;
 account_a uuid; account_b uuid; tag text:=upper(substr(replace(gen_random_uuid()::text,'-',''),1,12));
 wc text; mc text; ca text; cb text; ref text; day_now date:=public.ff_business_date(now());
 p jsonb; r jsonb; passed int:=0; before_counts jsonb; after_counts jsonb;
BEGIN
 SELECT jsonb_build_array((SELECT count(*) FROM auth.users),(SELECT count(*) FROM public.ff_profiles),(SELECT count(*) FROM ff_private.ff360_inventory_warehouses),(SELECT count(*) FROM ff_private.ff360_inventory_materials),(SELECT count(*) FROM ff_private.ff360_inventory_movements),(SELECT count(*) FROM ff_private.ff360_inventory_balances),(SELECT count(*) FROM ff_private.ff360_gl_accounts),(SELECT count(*) FROM ff_private.ff360_gl_entries),(SELECT count(*) FROM ff_private.ff360_gl_lines)) INTO before_counts;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'closed development gates required'; END IF;
 SELECT id INTO STRICT bid FROM public.ff_branches WHERE code='cairo' AND active;
 wc:='QA-W-'||tag;mc:='QA-M-'||tag;ca:='QA-A-'||tag;cb:='QA-B-'||tag;ref:='QA-OPEN-'||tag;
 BEGIN
  INSERT INTO auth.users(id) VALUES(actor);
  INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(actor,'SYNTHETIC QA ONLY','supervisor',true);
  INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,active,approval_ref) VALUES(wc,'SYNTHETIC QA ONLY','branch',bid,true,'QA fixture rollback only') RETURNING id INTO wid;
  INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,active,approval_ref) VALUES(mc,'SYNTHETIC QA ONLY','raw','kg',true,'QA fixture rollback only') RETURNING id INTO mid;
  INSERT INTO ff_private.ff360_inventory_movements(request_id,request_hash,scope_branch_id,material_id,movement_kind,to_warehouse_id,quantity,unit_snapshot,source_ref,reason,approval_ref,created_by,business_date)
  VALUES(gen_random_uuid(),repeat('0',64),bid,mid,'opening',wid,3.125,'kg',ref,'QA fixture rollback only','QA fixture rollback only',actor,day_now) RETURNING id INTO movement;
  INSERT INTO ff_private.ff360_inventory_balances(warehouse_id,material_id,opening_movement_id,quantity) VALUES(wid,mid,movement,3.125);
  INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,active,approval_ref) VALUES(ca,'SYNTHETIC QA ONLY','asset',true,'QA fixture rollback only') RETURNING id INTO account_a;
  INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,active,approval_ref) VALUES(cb,'SYNTHETIC QA ONLY','equity',true,'QA fixture rollback only') RETURNING id INTO account_b;
  INSERT INTO ff_private.ff360_gl_entries(request_id,branch_id,business_date,created_by,description,approval_ref,source_kind,manual_ref,request_hash) VALUES(gen_random_uuid(),bid,day_now,actor,'QA fixture rollback only','QA fixture rollback only','manual',ref,repeat('0',64)) RETURNING id INTO journal;
  INSERT INTO ff_private.ff360_gl_lines(entry_id,line_no,account_id,account_code_snapshot,account_name_snapshot,debit,credit) VALUES(journal,1,account_a,ca,'SYNTHETIC QA ONLY',125.25,0),(journal,2,account_b,cb,'SYNTHETIC QA ONLY',0,125.25);
  UPDATE ff_private.ff360_gl_entries SET sealed=true WHERE id=journal;
  SET CONSTRAINTS ALL IMMEDIATE;
  passed:=passed+1;
  p:=jsonb_build_object('branch_code','cairo','business_date',day_now::text,'evidence_ref','QA fixture rollback only','lines',jsonb_build_array(jsonb_build_object('warehouse_code',wc,'material_code',mc,'base_unit','kg','quantity',3.125,'source_ref',ref)));
  r:=ff_private.ff360_inventory_opening_import_preview(p);
  IF r->>'status' IS DISTINCT FROM 'blocked' OR r->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r->'issues') v WHERE v->>'code'='opening_already_recorded') OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r->'issues') v WHERE v->>'code'='source_ref_already_used') THEN RAISE EXCEPTION 'opening duplicate not blocked: %',r; END IF;
  passed:=passed+1;
  r:=ff_private.ff360_inventory_opening_import_preview(jsonb_set(p,'{lines,0,source_ref}',to_jsonb(ref||'-NEW')));
  IF r->>'status' IS DISTINCT FROM 'blocked' OR r->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r->'issues') v WHERE v->>'code'='opening_already_recorded') OR EXISTS(SELECT 1 FROM jsonb_array_elements(r->'issues') v WHERE v->>'code'='source_ref_already_used') THEN RAISE EXCEPTION 'existing balance not independently blocked'; END IF;
  passed:=passed+1;
  p:=jsonb_build_object('branch_code','cairo','business_date',day_now::text,'manual_ref',ref,'evidence_ref','QA fixture rollback only','lines',jsonb_build_array(jsonb_build_object('account_code',ca,'debit',125.25,'credit',0),jsonb_build_object('account_code',cb,'debit',0,'credit',125.25)));
  r:=ff_private.ff360_gl_opening_import_preview(p);
  IF r->>'status' IS DISTINCT FROM 'blocked' OR r->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR NOT coalesce((r->'issues')?'manual_reference_already_used',false) THEN RAISE EXCEPTION 'existing GL reference not blocked'; END IF;
  passed:=passed+1;
  r:=ff_private.ff360_gl_opening_import_preview(jsonb_set(p,'{manual_ref}',to_jsonb(ref||'-NEW')));
  IF r->>'status' IS DISTINCT FROM 'ready_for_review' OR r->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR r->'requires_approval' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'fresh GL reference fixture failed'; END IF;
  passed:=passed+1;
  RAISE EXCEPTION USING ERRCODE='PZ001',MESSAGE='intentional opening fixture rollback';
 EXCEPTION WHEN SQLSTATE 'PZ001' THEN
  IF SQLERRM IS DISTINCT FROM 'intentional opening fixture rollback' OR passed<>5 THEN RAISE EXCEPTION 'unexpected rollback marker'; END IF;
 END;
 SELECT jsonb_build_array((SELECT count(*) FROM auth.users),(SELECT count(*) FROM public.ff_profiles),(SELECT count(*) FROM ff_private.ff360_inventory_warehouses),(SELECT count(*) FROM ff_private.ff360_inventory_materials),(SELECT count(*) FROM ff_private.ff360_inventory_movements),(SELECT count(*) FROM ff_private.ff360_inventory_balances),(SELECT count(*) FROM ff_private.ff360_gl_accounts),(SELECT count(*) FROM ff_private.ff360_gl_entries),(SELECT count(*) FROM ff_private.ff360_gl_lines)) INTO after_counts;
 IF before_counts IS DISTINCT FROM after_counts OR EXISTS(SELECT 1 FROM auth.users WHERE id=actor) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries WHERE id=journal) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements WHERE id=movement) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'fixture residue or gate change'; END IF;
END; $qa$;
SELECT 'PASS' result,5 fixture_checks,(SELECT count(*) FROM ff_private.ff360_gl_entries) journal_entries,(SELECT count(*) FROM ff_private.ff360_inventory_movements) movements,(SELECT count(*) FROM ff_private.ff360_inventory_balances) balances;
