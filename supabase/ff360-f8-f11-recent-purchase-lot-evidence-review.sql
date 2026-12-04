-- F8/F11: scoped date evidence for receipts in the last seven local calendar dates.
-- A recorded expiry date is not an available stock lot, an expiry policy, or an automatic disposition.
-- No stock movement, allocation, quarantine, approval, permission or gate change.
DO $pre$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_institutional_dev_status(uuid)'::regprocedure)) <> '899bc46847eea6827e692069e6af5113' THEN RAISE EXCEPTION 'Institutional source changed';END IF;
 IF to_regprocedure('ff_private.ff360_receipt_lot_review_counts(date,date,numeric,jsonb,boolean)') IS NOT NULL OR to_regprocedure('ff_private.ff360_purchase_lot_review_recent(uuid)') IS NOT NULL THEN RAISE EXCEPTION 'Existing functions require reconciliation';END IF;
END $pre$;
CREATE FUNCTION ff_private.ff360_receipt_lot_review_counts(p_today date,p_received date,p_quantity numeric,p_lots jsonb,p_binding_valid boolean)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
DECLARE empty_counts jsonb:='{"lot_records":0,"past_date_lots":0,"today_date_lots":0,"future_date_lots":0,"before_receipt_lots":0,"same_receipt_day_lots":0,"missing_production_date_lots":0}'::jsonb; result jsonb;
BEGIN
 IF p_today IS NULL OR NOT isfinite(p_today) OR p_received IS NULL OR NOT isfinite(p_received) OR p_received>p_today OR p_quantity IS NULL OR p_quantity::text IN ('NaN','Infinity','-Infinity') OR p_quantity<=0 OR p_quantity>100000000000 OR p_quantity<>round(p_quantity,6) OR p_binding_valid IS DISTINCT FROM true THEN RETURN empty_counts||'{"state":"review_required"}'::jsonb;END IF;
 IF p_lots IS NULL THEN RETURN empty_counts||'{"state":"missing"}'::jsonb;END IF;
 BEGIN
  IF p_lots IS DISTINCT FROM ff_private.ff360_canonical_receipt_lots(p_lots,p_quantity,p_received) THEN RETURN empty_counts||'{"state":"review_required"}'::jsonb;END IF;
 EXCEPTION WHEN data_exception THEN RETURN empty_counts||'{"state":"review_required"}'::jsonb;END;
 SELECT jsonb_build_object('state','recorded','lot_records',count(*),'past_date_lots',count(*) FILTER(WHERE expiry_on<p_today),'today_date_lots',count(*) FILTER(WHERE expiry_on=p_today),'future_date_lots',count(*) FILTER(WHERE expiry_on>p_today),'before_receipt_lots',count(*) FILTER(WHERE expiry_on<p_received),'same_receipt_day_lots',count(*) FILTER(WHERE expiry_on=p_received),'missing_production_date_lots',count(*) FILTER(WHERE production_on IS NULL)) INTO result
 FROM jsonb_to_recordset(p_lots) x(expiry_on date,production_on date);
 RETURN result;
END $fn$;
CREATE FUNCTION ff_private.ff360_purchase_lot_review_recent(p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE today date:=(statement_timestamp() at time zone 'Asia/Aden')::date; result jsonb;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RETURN NULL;END IF;
 WITH scoped AS MATERIALIZED(
  SELECT r.id,r.received_base_quantity,(r.received_at AT TIME ZONE 'Asia/Aden')::date AS received_on,o.warehouse_id,l.material_id,l.base_unit,w.branch_id,
   coalesce(m.movement_kind='receipt' AND m.to_warehouse_id=o.warehouse_id AND m.material_id=l.material_id AND m.unit_snapshot=l.base_unit AND m.quantity=r.received_base_quantity,false) AS receipt_valid
  FROM ff_private.ff360_purchase_receipts r
  JOIN ff_private.ff360_purchase_order_lines l ON l.id=r.order_line_id
  JOIN ff_private.ff360_purchase_orders o ON o.id=l.order_id
  JOIN ff_private.ff360_inventory_warehouses w ON w.id=o.warehouse_id
  LEFT JOIN ff_private.ff360_inventory_movements m ON m.id=r.stock_movement_id
  WHERE ((w.branch_id IS NULL AND p_branch IS NULL AND w.warehouse_kind='central') OR (ff_private.ff360_is_operating_branch(w.branch_id) AND (p_branch IS NULL OR w.branch_id=p_branch)))
  AND r.received_at>=((today-6)::timestamp AT TIME ZONE 'Asia/Aden') AND r.received_at<((today+1)::timestamp AT TIME ZONE 'Asia/Aden')
 ), classified AS MATERIALIZED(
  SELECT ff_private.ff360_receipt_lot_review_counts(today,s.received_on,s.received_base_quantity,e.lots,
   s.receipt_valid AND (e.id IS NULL OR coalesce(e.current_count=1 AND e.warehouse_id=s.warehouse_id AND e.material_id=s.material_id AND e.unit_snapshot=s.base_unit AND e.receipt_base_quantity=s.received_base_quantity AND e.received_on=s.received_on AND (e.scope_branch_id IS NULL OR e.scope_branch_id=s.branch_id),false))) AS item
  FROM scoped s LEFT JOIN LATERAL (
    SELECT x.*,count(*) OVER() AS current_count FROM ff_private.ff360_purchase_lot_evidence x
    WHERE x.receipt_id=s.id AND NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_lot_evidence n WHERE n.supersedes=x.id)
    ORDER BY x.recorded_at DESC,x.id DESC LIMIT 1
  ) e ON true
 )
 SELECT jsonb_build_object('source','ff360_purchase_lot_review_recent','schema_version',1,'mode','receipt_date_evidence_only','scope','operating_branches_plus_central_when_global','branch_id',p_branch,'timezone','Asia/Aden','as_of',statement_timestamp(),'start',today-6,'end',today,'receipts',count(*),'recorded',count(*) FILTER(WHERE item->>'state'='recorded'),'missing',count(*) FILTER(WHERE item->>'state'='missing'),'review_required',count(*) FILTER(WHERE item->>'state'='review_required'),'lot_records',coalesce(sum((item->>'lot_records')::bigint),0),'past_date_lots',coalesce(sum((item->>'past_date_lots')::bigint),0),'today_date_lots',coalesce(sum((item->>'today_date_lots')::bigint),0),'future_date_lots',coalesce(sum((item->>'future_date_lots')::bigint),0),'before_receipt_lots',coalesce(sum((item->>'before_receipt_lots')::bigint),0),'same_receipt_day_lots',coalesce(sum((item->>'same_receipt_day_lots')::bigint),0),'missing_production_date_lots',coalesce(sum((item->>'missing_production_date_lots')::bigint),0),'available_stock_inferred',false,'automatic_action',false)
 INTO result FROM classified;
 RETURN result;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_receipt_lot_review_counts(date,date,numeric,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION ff_private.ff360_purchase_lot_review_recent(uuid) FROM PUBLIC,anon,authenticated,service_role;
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
 RETURN result || jsonb_build_object('purchase_lot_review',ff_private.ff360_purchase_lot_review_recent(p_branch),'hr_month_review',ff_private.ff360_hr_month_review_rollup(p_branch),'material_reference_preview',CASE WHEN p_branch IS NULL THEN (SELECT jsonb_build_object('source_at',s.source_at,'source_hash',s.source_hash,'snapshot',s.snapshot) FROM ff_private.ff360_material_reference_snapshots s ORDER BY s.source_at DESC,s.source_hash LIMIT 1) ELSE NULL END);
END $function$;
DO $qa$
DECLARE d date:='2026-12-04'; received date:='2026-12-02'; v jsonb; j jsonb;
BEGIN
 j:=ff_private.ff360_canonical_receipt_lots('[{"lot_code":"A","quantity":1,"production_on":null,"expiry_on":"2026-12-01"},{"lot_code":"B","quantity":1,"production_on":"2026-11-20","expiry_on":"2026-12-02"},{"lot_code":"C","quantity":1,"expiry_on":"2026-12-04"},{"lot_code":"D","quantity":1,"expiry_on":"2026-12-07"}]'::jsonb,4,received);
 v:=ff_private.ff360_receipt_lot_review_counts(d,received,4,j,true);
 IF v IS DISTINCT FROM '{"state":"recorded","lot_records":4,"past_date_lots":2,"today_date_lots":1,"future_date_lots":1,"before_receipt_lots":1,"same_receipt_day_lots":1,"missing_production_date_lots":3}'::jsonb THEN RAISE EXCEPTION 'Date partition incorrect';END IF;
 IF (ff_private.ff360_receipt_lot_review_counts(d,received,4,NULL,true)->>'state') IS DISTINCT FROM 'missing' THEN RAISE EXCEPTION 'Missing evidence state';END IF;
 IF (ff_private.ff360_receipt_lot_review_counts(d,received,4,NULL,false)->>'state') IS DISTINCT FROM 'review_required' THEN RAISE EXCEPTION 'Invalid receipt disguised as missing';END IF;
 IF (ff_private.ff360_receipt_lot_review_counts(d,received,5,j,true)->>'state') IS DISTINCT FROM 'review_required' THEN RAISE EXCEPTION 'Quantity mismatch accepted';END IF;
 IF (ff_private.ff360_receipt_lot_review_counts(d,received,4,jsonb_set(j,'{0,expiry_on}','"2026-02-30"'),true)->>'state') IS DISTINCT FROM 'review_required' THEN RAISE EXCEPTION 'Invalid date accepted';END IF;
 IF (ff_private.ff360_receipt_lot_review_counts(d,received,4,jsonb_build_array(j->3,j->2,j->1,j->0),true)->>'state') IS DISTINCT FROM 'review_required' THEN RAISE EXCEPTION 'Noncanonical evidence accepted';END IF;
 IF (ff_private.ff360_receipt_lot_review_counts(d,d+1,4,j,true)->>'state') IS DISTINCT FROM 'review_required' THEN RAISE EXCEPTION 'Future receipt accepted';END IF;
 IF ff_private.ff360_purchase_lot_review_recent(NULL) IS NOT NULL OR ff_private.ff360_purchase_lot_review_recent('00000000-0000-0000-0000-000000000001'::uuid) IS NOT NULL OR ff_private.ff360_institutional_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'Unbound review access';END IF;
 IF EXISTS(SELECT 1 FROM pg_roles r CROSS JOIN pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace WHERE r.rolname IN ('anon','authenticated','service_role') AND ns.nspname='ff_private' AND p.proname IN ('ff360_receipt_lot_review_counts','ff360_purchase_lot_review_recent','ff360_institutional_dev_status') AND has_function_privilege(r.rolname,p.oid,'EXECUTE')) THEN RAISE EXCEPTION 'Unexpected client execute';END IF;
END $qa$;
