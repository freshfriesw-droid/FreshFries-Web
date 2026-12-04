BEGIN;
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
 RETURN result;
END $function$
;
DO $qa$
DECLARE m uuid;ms uuid;c uuid;cs uuid;b uuid;b2 uuid;a jsonb;mat uuid;w1 uuid;w2 uuid;sup uuid:=gen_random_uuid();po uuid;ln uuid;r1 uuid;ship uuid;ls jsonb;
BEGIN
 SELECT p.user_id,se.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions se ON se.user_id=p.user_id WHERE p.role='manager' AND p.active AND (se.not_after IS NULL OR se.not_after>now()) ORDER BY se.created_at DESC LIMIT 1;
 SELECT p.user_id,se.id INTO c,cs FROM public.ff_profiles p JOIN auth.sessions se ON se.user_id=p.user_id WHERE p.role='customer_service' AND p.active AND (se.not_after IS NULL OR se.not_after>now()) ORDER BY se.created_at DESC LIMIT 1;
 SELECT id INTO STRICT b FROM public.ff_branches WHERE code='cairo' AND active; SELECT id INTO STRICT b2 FROM public.ff_branches WHERE code='sam_mall' AND active;
 IF m IS NULL OR c IS NULL THEN RAISE EXCEPTION 'session fixture unavailable';END IF;
 IF ff_private.ff360_institutional_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'anonymous permitted';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES('QA-REPORT-SOURCE','QA material','raw','kg','QA approval') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-REPORT-SOURCE','QA central','central',NULL,'QA approval') RETURNING id INTO w1;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES('QA-REPORT-DEST','QA branch','branch',b,'QA approval') RETURNING id INTO w2;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),NULL,'opening',mat,NULL,w1,10,'QA-REPORT-OPEN1','QA opening','QA approval');
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),b,'opening',mat,NULL,w2,0,'QA-REPORT-OPEN2','QA opening','QA approval');
 ship:=ff_private.ff360_dispatch_stock_dev(gen_random_uuid(),'QA-REPORT-SHIP',mat,w1,w2,2,'QA evidence','QA approval');
 INSERT INTO ff_private.ff360_purchase_supplier_refs(supplier_id,knowledge_source,knowledge_record_ref,verified,verification_ref) VALUES(sup,'Fresh Fries Knowledge Hub','QA only',true,'QA evidence');
 ls:=jsonb_build_array(jsonb_build_object('material_id',mat,'unit','kg','qty',3,'unit_price',100));
 po:=ff_private.ff360_purchase_order_dev(gen_random_uuid(),b,sup,w2,'QA-REPORT-PO','QA approval',ls);
 SELECT id INTO STRICT ln FROM ff_private.ff360_purchase_order_lines WHERE order_id=po;
 r1:=ff_private.ff360_purchase_receive_dev(gen_random_uuid(),b,ln,3,'QA-REPORT-R1','QA evidence','QA approval');
 PERFORM ff_private.ff360_purchase_match_invoice_dev(gen_random_uuid(),b,sup,'QA-REPORT-INV',(now() at time zone 'Asia/Aden')::date,300,'QA document','QA approval',ARRAY[r1]);
 SET CONSTRAINTS ALL IMMEDIATE;
 a:=public.ff80_dashboard_metrics(NULL)->'ff360_center'->'institutional_development';
 IF a->'inventory'->>'dispatches' IS DISTINCT FROM '1' OR a->'inventory'->>'in_transit' IS DISTINCT FROM '1' OR a->'inventory'->>'confirmed_transfers' IS DISTINCT FROM '0' OR a->'purchases'->>'matched_invoices' IS DISTINCT FROM '1' OR a->'purchases'->>'matched_receipts' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'global source count mismatch';END IF;
 a:=public.ff80_dashboard_metrics(b)->'ff360_center'->'institutional_development';
 IF a->'inventory'->>'in_transit' IS DISTINCT FROM '1' OR a->'purchases'->>'matched_invoices' IS DISTINCT FROM '1' OR a->'hr' IS DISTINCT FROM 'null'::jsonb THEN RAISE EXCEPTION 'branch source count mismatch';END IF;
 a:=public.ff80_dashboard_metrics(b2)->'ff360_center'->'institutional_development';
 IF a->'inventory'->>'dispatches' IS DISTINCT FROM '0' OR a->'purchases'->>'matched_invoices' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'other branch leak';END IF;
 SET CONSTRAINTS ALL DEFERRED;
 PERFORM ff_private.ff360_receive_dispatched_stock_dev(gen_random_uuid(),ship,2,'QA receipt','QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 a:=public.ff80_dashboard_metrics(b)->'ff360_center'->'institutional_development';
 IF a->'inventory'->>'dispatches' IS DISTINCT FROM '1' OR a->'inventory'->>'in_transit' IS DISTINCT FROM '0' OR a->'inventory'->>'confirmed_transfers' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'confirmation count mismatch';END IF;
 PERFORM set_config('request.jwt.claim.sub',c::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'session_id',cs,'role','authenticated')::text,true);
 IF ff_private.ff360_institutional_dev_status(NULL) IS NOT NULL OR public.ff80_dashboard_metrics(NULL) ? 'ff360_center' THEN RAISE EXCEPTION 'nonmanager permitted';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback report QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_stock_dispatches) OR EXISTS(SELECT 1 FROM ff_private.ff360_purchase_invoice_matches) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_movements) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;