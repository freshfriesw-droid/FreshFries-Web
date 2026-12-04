-- Applied migration 20261204073519
-- F8/F11: scoped aggregate stock-limit review in existing A08 read envelope.
-- Never a count of all prospective reference materials; only configured or opened operational pairs.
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
 'inventory_limit_review',(SELECT jsonb_build_object('source','ff360_inventory_limit_review','mode','development_limit_review_only','branch_id',p_branch)||to_jsonb(s) FROM (SELECT count(*) AS pairs,count(*) FILTER(WHERE r.limit_revision_id IS NOT NULL) AS configured,count(*) FILTER(WHERE r.limit_status='not_configured') AS not_configured,count(*) FILTER(WHERE r.limit_status='opening_required') AS opening_required,count(*) FILTER(WHERE r.limit_status='below_minimum') AS below_minimum,count(*) FILTER(WHERE r.limit_status='above_maximum') AS above_maximum,count(*) FILTER(WHERE r.limit_status='within_limits') AS within_limits,count(*) FILTER(WHERE r.limit_status IN ('inactive_reference','unit_review','limit_review','ledger_review')) AS review_required FROM ff_private.ff360_inventory_limit_review r JOIN warehouses w ON w.id=r.warehouse_id) s),
 'inventory_count_review',(SELECT jsonb_build_object('source','ff360_inventory_count_review','mode','development_observations_only','branch_id',p_branch,'observations',count(*),'matched',count(*) FILTER(WHERE c.difference=0),'variance_observed',count(*) FILTER(WHERE c.difference<>0),'same_book_revision',count(*) FILTER(WHERE b.opening_movement_id=c.opening_movement_id AND b.updated_at=c.book_updated_at AND b.quantity=c.book_quantity),'changed_book_revision',count(*) FILTER(WHERE NOT coalesce(b.opening_movement_id=c.opening_movement_id AND b.updated_at=c.book_updated_at AND b.quantity=c.book_quantity,false))) FROM ff_private.ff360_inventory_count_observations c JOIN warehouses w ON w.id=c.warehouse_id LEFT JOIN ff_private.ff360_inventory_balances b ON b.warehouse_id=c.warehouse_id AND b.material_id=c.material_id),
 'hr_day_review',(SELECT jsonb_build_object('source','ff360_hr_day_review_rollup','mode','development_day_review_only','branch_id',p_branch,'review_records',coalesce(sum(r.review_records),0),'current_days',coalesce(sum(r.current_days),0),'superseded_records',coalesce(sum(r.superseded_records),0),'present_review',coalesce(sum(r.present_review),0),'absence_review',coalesce(sum(r.absence_review),0),'leave_review',coalesce(sum(r.leave_review),0),'rest_day_review',coalesce(sum(r.rest_day_review),0)) FROM ff_private.ff360_hr_day_review_rollup r JOIN branches b ON b.id=r.branch_id),
 'hr',CASE WHEN p_branch IS NULL THEN (SELECT jsonb_build_object('scope','global_identity_review_only','candidates',candidates,'verified',verified,'pending',pending,'profile_candidates',profile_candidates,'staff_candidates',staff_candidates) FROM ff_private.ff360_hr_identity_review_status) ELSE NULL END)
 INTO result;
 RETURN result || jsonb_build_object('material_reference_preview',CASE WHEN p_branch IS NULL THEN (SELECT jsonb_build_object('source_at',s.source_at,'source_hash',s.source_hash,'snapshot',s.snapshot) FROM ff_private.ff360_material_reference_snapshots s ORDER BY s.source_at DESC,s.source_hash LIMIT 1) ELSE NULL END);
END $function$
;
CREATE TEMP TABLE ff360_limit_qa_fixture(warehouse_id uuid,limit_revision_id uuid,limit_status text) ON COMMIT DROP;
INSERT INTO pg_temp.ff360_limit_qa_fixture VALUES
('00000000-0000-4000-8000-000000000011',NULL,'not_configured'),
('00000000-0000-4000-8000-000000000011',gen_random_uuid(),'below_minimum'),
('00000000-0000-4000-8000-000000000011',gen_random_uuid(),'within_limits'),
('00000000-0000-4000-8000-000000000012',gen_random_uuid(),'above_maximum'),
('00000000-0000-4000-8000-000000000012',gen_random_uuid(),'opening_required'),
('00000000-0000-4000-8000-000000000012',gen_random_uuid(),'unit_review');
CREATE TEMP VIEW ff360_limit_qa_rollup AS SELECT r.warehouse_id,count(*) AS pairs,count(*) FILTER(WHERE r.limit_revision_id IS NOT NULL) AS configured,count(*) FILTER(WHERE r.limit_status='not_configured') AS not_configured,count(*) FILTER(WHERE r.limit_status='opening_required') AS opening_required,count(*) FILTER(WHERE r.limit_status='below_minimum') AS below_minimum,count(*) FILTER(WHERE r.limit_status='above_maximum') AS above_maximum,count(*) FILTER(WHERE r.limit_status='within_limits') AS within_limits,count(*) FILTER(WHERE r.limit_status IN ('inactive_reference','unit_review','limit_review','ledger_review')) AS review_required FROM pg_temp.ff360_limit_qa_fixture r GROUP BY r.warehouse_id;
DO $qa$
DECLARE a record;b record;g record;hits integer:=0;
BEGIN
 SELECT * INTO STRICT a FROM pg_temp.ff360_limit_qa_rollup WHERE warehouse_id='00000000-0000-4000-8000-000000000011';
 SELECT * INTO STRICT b FROM pg_temp.ff360_limit_qa_rollup WHERE warehouse_id='00000000-0000-4000-8000-000000000012';
 SELECT count(*) AS pairs,count(*) FILTER(WHERE r.limit_revision_id IS NOT NULL) AS configured,count(*) FILTER(WHERE r.limit_status='not_configured') AS not_configured,count(*) FILTER(WHERE r.limit_status='opening_required') AS opening_required,count(*) FILTER(WHERE r.limit_status='below_minimum') AS below_minimum,count(*) FILTER(WHERE r.limit_status='above_maximum') AS above_maximum,count(*) FILTER(WHERE r.limit_status='within_limits') AS within_limits,count(*) FILTER(WHERE r.limit_status IN ('inactive_reference','unit_review','limit_review','ledger_review')) AS review_required INTO g FROM pg_temp.ff360_limit_qa_fixture r;
 IF a.pairs<>3 OR a.configured<>2 OR a.not_configured<>1 OR a.below_minimum<>1 OR a.within_limits<>1 THEN RAISE EXCEPTION 'first scope counts mismatch';END IF;hits:=hits+1;
 IF b.pairs<>3 OR b.configured<>3 OR b.above_maximum<>1 OR b.opening_required<>1 OR b.review_required<>1 OR b.below_minimum<>0 THEN RAISE EXCEPTION 'second scope counts mismatch';END IF;hits:=hits+1;
 IF g.pairs<>6 OR g.configured<>5 OR g.not_configured<>1 OR g.below_minimum<>1 OR g.within_limits<>1 OR g.above_maximum<>1 OR g.opening_required<>1 OR g.review_required<>1 THEN RAISE EXCEPTION 'global counts mismatch';END IF;hits:=hits+1;
 IF EXISTS(SELECT 1 FROM pg_temp.ff360_limit_qa_rollup WHERE pairs<>not_configured+opening_required+below_minimum+above_maximum+within_limits+review_required OR configured>pairs) THEN RAISE EXCEPTION 'partition mismatch';END IF;hits:=hits+1;
 SELECT count(*) AS pairs,count(*) FILTER(WHERE r.limit_revision_id IS NOT NULL) AS configured,count(*) FILTER(WHERE r.limit_status='not_configured') AS not_configured,count(*) FILTER(WHERE r.limit_status='opening_required') AS opening_required,count(*) FILTER(WHERE r.limit_status='below_minimum') AS below_minimum,count(*) FILTER(WHERE r.limit_status='above_maximum') AS above_maximum,count(*) FILTER(WHERE r.limit_status='within_limits') AS within_limits,count(*) FILTER(WHERE r.limit_status IN ('inactive_reference','unit_review','limit_review','ledger_review')) AS review_required INTO g FROM ff_private.ff360_inventory_limit_review r;
 IF g.pairs<>g.not_configured+g.opening_required+g.below_minimum+g.above_maximum+g.within_limits+g.review_required THEN RAISE EXCEPTION 'actual partition mismatch';END IF;hits:=hits+1;
 IF ff_private.ff360_institutional_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'unbound manager read accepted';END IF;hits:=hits+1;
 IF hits<>6 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;
DROP VIEW pg_temp.ff360_limit_qa_rollup;

