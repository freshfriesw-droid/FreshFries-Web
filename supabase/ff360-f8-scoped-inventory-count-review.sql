-- Applied migration 20261204070304
-- F8/F11: scoped count observation review through existing A08 read envelope.
-- Count observations, not balances or approved adjustments. No new client RPC or grant.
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
 'inventory_count_review',(SELECT jsonb_build_object('source','ff360_inventory_count_review','mode','development_observations_only','branch_id',p_branch,'observations',count(*),'matched',count(*) FILTER(WHERE c.difference=0),'variance_observed',count(*) FILTER(WHERE c.difference<>0),'same_book_revision',count(*) FILTER(WHERE b.opening_movement_id=c.opening_movement_id AND b.updated_at=c.book_updated_at AND b.quantity=c.book_quantity),'changed_book_revision',count(*) FILTER(WHERE NOT coalesce(b.opening_movement_id=c.opening_movement_id AND b.updated_at=c.book_updated_at AND b.quantity=c.book_quantity,false))) FROM ff_private.ff360_inventory_count_observations c JOIN warehouses w ON w.id=c.warehouse_id LEFT JOIN ff_private.ff360_inventory_balances b ON b.warehouse_id=c.warehouse_id AND b.material_id=c.material_id),
 'hr',CASE WHEN p_branch IS NULL THEN (SELECT jsonb_build_object('scope','global_identity_review_only','candidates',candidates,'verified',verified,'pending',pending,'profile_candidates',profile_candidates,'staff_candidates',staff_candidates) FROM ff_private.ff360_hr_identity_review_status) ELSE NULL END)
 INTO result;
 RETURN result || jsonb_build_object('material_reference_preview',CASE WHEN p_branch IS NULL THEN (SELECT jsonb_build_object('source_at',s.source_at,'source_hash',s.source_hash,'snapshot',s.snapshot) FROM ff_private.ff360_material_reference_snapshots s ORDER BY s.source_at DESC,s.source_hash LIMIT 1) ELSE NULL END);
END $function$
;
DO $qa$
DECLARE actor_key uuid;session_key uuid;branch_key uuid;other_branch uuid;mat uuid;wh uuid;central uuid;book_at timestamptz;before_gate boolean;prefix text:='QA-CR-'||gen_random_uuid()::text;g0 jsonb;b0 jsonb;o0 jsonb;g1 jsonb;b1 jsonb;o1 jsonb;hits int:=0;
BEGIN
 IF ff_private.ff360_institutional_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'unbound read accepted';END IF;hits:=hits+1;
 SELECT p.user_id,s.id INTO actor_key,session_key FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT id INTO STRICT branch_key FROM public.ff_branches WHERE code='cairo' AND active;
 SELECT id INTO other_branch FROM public.ff_branches WHERE id<>branch_key AND ff_private.ff360_is_operating_branch(id) ORDER BY id LIMIT 1;
 SELECT enabled INTO STRICT before_gate FROM ff_private.ff360_inventory_dev_gate WHERE singleton;
 IF actor_key IS NULL OR other_branch IS NULL OR before_gate THEN RAISE EXCEPTION 'safe fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',actor_key::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',actor_key,'session_id',session_key,'role','authenticated')::text,true);
 g0:=ff_private.ff360_institutional_dev_status(NULL)->'inventory_count_review';
 b0:=ff_private.ff360_institutional_dev_status(branch_key)->'inventory_count_review';
 o0:=ff_private.ff360_institutional_dev_status(other_branch)->'inventory_count_review';
 IF g0 IS NULL OR b0 IS NULL OR o0 IS NULL OR g0->>'source' IS DISTINCT FROM 'ff360_inventory_count_review' OR b0->>'branch_id' IS DISTINCT FROM branch_key::text THEN RAISE EXCEPTION 'scope contract missing';END IF;hits:=hits+1;
 UPDATE ff_private.ff360_inventory_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_inventory_materials(material_code,name,material_kind,base_unit,approval_ref) VALUES(upper(prefix),'QA count report material','raw','kg','QA fixture only') RETURNING id INTO mat;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES(upper(prefix)||'-B','QA count report branch','branch',branch_key,'QA fixture only') RETURNING id INTO wh;
 INSERT INTO ff_private.ff360_inventory_warehouses(warehouse_code,name,warehouse_kind,branch_id,approval_ref) VALUES(upper(prefix)||'-C','QA count report central','central',NULL,'QA fixture only') RETURNING id INTO central;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),branch_key,'opening',mat,NULL,wh,10,prefix||'-OPEN-B','QA explicit opening','QA fixture only');
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),NULL,'opening',mat,NULL,central,5,prefix||'-OPEN-C','QA explicit opening','QA fixture only');
 SET CONSTRAINTS ALL IMMEDIATE;
 SELECT updated_at INTO STRICT book_at FROM ff_private.ff360_inventory_balances WHERE warehouse_id=wh AND material_id=mat;
 PERFORM ff_private.ff360_inventory_record_count_dev(gen_random_uuid(),branch_key,wh,mat,'daily',prefix||'-1',10,book_at,8,'QA evidence','QA authorization');
 SET CONSTRAINTS ALL DEFERRED;
 PERFORM ff_private.ff360_inventory_move_dev(gen_random_uuid(),branch_key,'issue',mat,wh,NULL,2,prefix||'-ISSUE','QA issue only','QA fixture only');
 SET CONSTRAINTS ALL IMMEDIATE;
 SELECT updated_at INTO STRICT book_at FROM ff_private.ff360_inventory_balances WHERE warehouse_id=wh AND material_id=mat;
 PERFORM ff_private.ff360_inventory_record_count_dev(gen_random_uuid(),branch_key,wh,mat,'periodic',prefix||'-2',8,book_at,8,'QA evidence','QA authorization');
 SELECT updated_at INTO STRICT book_at FROM ff_private.ff360_inventory_balances WHERE warehouse_id=central AND material_id=mat;
 PERFORM ff_private.ff360_inventory_record_count_dev(gen_random_uuid(),NULL,central,mat,'surprise',prefix||'-3',5,book_at,5,'QA evidence','QA authorization');
 g1:=ff_private.ff360_institutional_dev_status(NULL)->'inventory_count_review';
 b1:=ff_private.ff360_institutional_dev_status(branch_key)->'inventory_count_review';
 o1:=ff_private.ff360_institutional_dev_status(other_branch)->'inventory_count_review';
 IF (g1->>'observations')::bigint-(g0->>'observations')::bigint<>3 OR (g1->>'matched')::bigint-(g0->>'matched')::bigint<>2 OR (g1->>'variance_observed')::bigint-(g0->>'variance_observed')::bigint<>1 THEN RAISE EXCEPTION 'global count mismatch';END IF;hits:=hits+1;
 IF (b1->>'observations')::bigint-(b0->>'observations')::bigint<>2 OR (b1->>'matched')::bigint-(b0->>'matched')::bigint<>1 OR (b1->>'variance_observed')::bigint-(b0->>'variance_observed')::bigint<>1 THEN RAISE EXCEPTION 'branch count mismatch';END IF;hits:=hits+1;
 IF o1 IS DISTINCT FROM o0 THEN RAISE EXCEPTION 'cross-branch count leak';END IF;hits:=hits+1;
 IF (g1->>'same_book_revision')::bigint-(g0->>'same_book_revision')::bigint<>2 OR (g1->>'changed_book_revision')::bigint-(g0->>'changed_book_revision')::bigint<>1 OR (b1->>'same_book_revision')::bigint-(b0->>'same_book_revision')::bigint<>1 OR (b1->>'changed_book_revision')::bigint-(b0->>'changed_book_revision')::bigint<>1 THEN RAISE EXCEPTION 'revision count mismatch';END IF;hits:=hits+1;
 IF (g1->>'observations')::bigint<>(g1->>'matched')::bigint+(g1->>'variance_observed')::bigint OR (g1->>'observations')::bigint<>(g1->>'same_book_revision')::bigint+(g1->>'changed_book_revision')::bigint THEN RAISE EXCEPTION 'count partition mismatch';END IF;hits:=hits+1;
 IF hits<>7 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
 RAISE EXCEPTION USING ERRCODE='F8Q05',MESSAGE='fixture rollback';
 EXCEPTION WHEN SQLSTATE 'F8Q05' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_inventory_count_observations WHERE material_id=mat) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_materials WHERE id=mat) OR EXISTS(SELECT 1 FROM ff_private.ff360_inventory_warehouses WHERE id IN(wh,central)) OR (SELECT enabled FROM ff_private.ff360_inventory_dev_gate WHERE singleton) IS DISTINCT FROM before_gate THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;

