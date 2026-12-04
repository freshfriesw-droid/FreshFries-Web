-- F9/F11: aggregate coverage for verified, active, non-driver staff assigned to the three operating branches.
-- Global manager A08 only; no identity, amount, approval, source fingerprint, grant, transaction or gate change.
-- Calendar coverage includes future days of the current month; missing review is not absence.
DO $pre$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_institutional_dev_status(uuid)'::regprocedure)) <> 'd881fe4bcde38b7284a30fa2e64d4582' THEN RAISE EXCEPTION 'Institutional source changed'; END IF;
 IF to_regprocedure('ff_private.ff360_hr_month_review_totals(date,jsonb,text)') IS NOT NULL OR to_regprocedure('ff_private.ff360_hr_month_review_rollup(uuid)') IS NOT NULL THEN RAISE EXCEPTION 'Existing functions require reconciliation'; END IF;
END $pre$;
CREATE FUNCTION ff_private.ff360_hr_month_review_totals(p_month date,p_rows jsonb,p_integrity text)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
DECLARE n int; eligible bigint; reviewed bigint; missing bigint; complete bigint; conflict_count bigint; ref_count bigint; invalid bigint;
BEGIN
 IF p_month IS NULL OR NOT isfinite(p_month) OR p_month<>date_trunc('month',p_month::timestamp)::date OR p_month<date '2020-01-01' OR p_month>date '9999-11-01' OR jsonb_typeof(p_rows) IS DISTINCT FROM 'array' OR p_integrity IS NULL OR p_integrity NOT IN ('matched','inconsistent','unavailable') THEN RAISE EXCEPTION 'Invalid month rollup input' USING ERRCODE='22023';END IF;
 n:=(p_month+interval '1 month')::date-p_month;
 SELECT count(*),coalesce(sum(r.reviewed_days),0),coalesce(sum(r.unreviewed_days),0),count(*) FILTER(WHERE r.coverage_complete),count(*) FILTER(WHERE r.cross_scope_review_required),count(*) FILTER(WHERE r.salary_reference_present),
 count(*) FILTER(WHERE r.reviewed_days IS NULL OR r.unreviewed_days IS NULL OR r.reviewed_days NOT BETWEEN 0 AND n OR r.unreviewed_days NOT BETWEEN 0 AND n OR r.reviewed_days+r.unreviewed_days<>n OR r.coverage_complete IS DISTINCT FROM (r.unreviewed_days=0) OR r.cross_scope_review_required IS NULL OR r.salary_reference_present IS NULL OR r.month IS DISTINCT FROM p_month OR r.attendance_approved IS DISTINCT FROM false OR r.payroll_approved IS DISTINCT FROM false OR r.financial_posting IS DISTINCT FROM false)
 INTO eligible,reviewed,missing,complete,conflict_count,ref_count,invalid
 FROM jsonb_to_recordset(p_rows) r(month date,reviewed_days int,unreviewed_days int,coverage_complete boolean,cross_scope_review_required boolean,salary_reference_present boolean,attendance_approved boolean,payroll_approved boolean,financial_posting boolean);
 IF invalid<>0 THEN RAISE EXCEPTION 'Inconsistent monthly evidence' USING ERRCODE='22023';END IF;
 RETURN jsonb_build_object('month',p_month,'calendar_days',n,'eligible_staff',eligible,'expected_day_reviews',eligible*n,'reviewed_days',reviewed,'unreviewed_days',missing,'complete_staff',complete,'incomplete_staff',eligible-complete,'cross_scope_staff',conflict_count,'reference_integrity',p_integrity,'salary_reference_present_staff',CASE WHEN p_integrity='matched' THEN ref_count ELSE NULL END,'salary_reference_missing_staff',CASE WHEN p_integrity='matched' THEN eligible-ref_count ELSE NULL END,'attendance_approved',false,'payroll_approved',false,'financial_posting',false);
END $fn$;
CREATE FUNCTION ff_private.ff360_hr_month_review_rollup(p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE m date; evidence jsonb; integrity text;
BEGIN
 IF p_branch IS NOT NULL OR NOT ff_private.ff360_manager_context(NULL) THEN RETURN NULL; END IF;
 m:=date_trunc('month',public.ff_business_date(statement_timestamp())::timestamp)::date;
 integrity:=coalesce(ff_private.ff360_reference_local_content_integrity()->>'employee','unavailable');
 SELECT coalesce(jsonb_agg(ff_private.ff360_hr_month_evidence_dev(s.branch_id,c.employee_code,m) ORDER BY c.employee_code),'[]'::jsonb) INTO evidence
 FROM ff_private.ff360_hr_identity_candidates c JOIN public.ff_staff s ON s.id=c.staff_id
 WHERE c.state='verified' AND s.active AND s.role<>'driver' AND ff_private.ff360_is_operating_branch(s.branch_id);
 RETURN ff_private.ff360_hr_month_review_totals(m,evidence,integrity)||jsonb_build_object('source','ff360_hr_month_review_rollup','schema_version',1,'mode','development_calendar_coverage_only','scope','global_verified_operating_nondriver_staff','branch_id',NULL,'as_of',statement_timestamp(),'business_day',public.ff_business_date(statement_timestamp()),'month_closed',false,'includes_future_days',true);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_hr_month_review_totals(date,jsonb,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION ff_private.ff360_hr_month_review_rollup(uuid) FROM PUBLIC,anon,authenticated,service_role;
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
 RETURN result || jsonb_build_object('hr_month_review',ff_private.ff360_hr_month_review_rollup(p_branch),'material_reference_preview',CASE WHEN p_branch IS NULL THEN (SELECT jsonb_build_object('source_at',s.source_at,'source_hash',s.source_hash,'snapshot',s.snapshot) FROM ff_private.ff360_material_reference_snapshots s ORDER BY s.source_at DESC,s.source_hash LIMIT 1) ELSE NULL END);
END $function$;
DO $qa$
DECLARE m date:=date '2028-02-01'; x jsonb; y jsonb; rows jsonb; z jsonb;
BEGIN
 x:=ff_private.ff360_hr_month_coverage(m,'[]'::jsonb)||jsonb_build_object('cross_scope_review_required',false,'salary_reference_present',true);
 y:=ff_private.ff360_hr_month_coverage(m,'[{"day":"2028-02-01","status":"present"}]'::jsonb)||jsonb_build_object('cross_scope_review_required',true,'salary_reference_present',false);
 rows:=jsonb_build_array(x,y);
 z:=ff_private.ff360_hr_month_review_totals(m,rows,'matched');
 IF z->>'calendar_days'<>'29' OR z->>'eligible_staff'<>'2' OR z->>'expected_day_reviews'<>'58' OR z->>'reviewed_days'<>'1' OR z->>'unreviewed_days'<>'57' OR z->>'incomplete_staff'<>'2' OR z->>'cross_scope_staff'<>'1' OR z->>'salary_reference_present_staff'<>'1' OR z->>'salary_reference_missing_staff'<>'1' THEN RAISE EXCEPTION 'Leap month mixed coverage failed'; END IF;
 z:=ff_private.ff360_hr_month_review_totals(m,rows,'inconsistent');
 IF z->'salary_reference_present_staff' IS DISTINCT FROM 'null'::jsonb OR z->'salary_reference_missing_staff' IS DISTINCT FROM 'null'::jsonb OR z->>'reviewed_days'<>'1' THEN RAISE EXCEPTION 'Drift handling failed';END IF;
 z:=ff_private.ff360_hr_month_review_totals(m,'[]'::jsonb,'matched');
 IF z->>'eligible_staff'<>'0' OR z->>'expected_day_reviews'<>'0' OR z->>'complete_staff'<>'0' OR z->>'payroll_approved'<>'false' THEN RAISE EXCEPTION 'Empty set failed';END IF;
 BEGIN PERFORM ff_private.ff360_hr_month_review_totals(m,jsonb_build_array(x||'{"unreviewed_days":28}'::jsonb),'matched'); RAISE EXCEPTION 'Invalid partition accepted';EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_hr_month_review_totals(m,jsonb_build_array(x||'{"payroll_approved":true}'::jsonb),'matched'); RAISE EXCEPTION 'Approval claim accepted';EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_hr_month_review_totals(m,jsonb_build_array(x||'{"month":"2028-01-01"}'::jsonb),'matched'); RAISE EXCEPTION 'Foreign month accepted';EXCEPTION WHEN invalid_parameter_value THEN NULL;END;
 IF ff_private.ff360_hr_month_review_rollup(NULL) IS NOT NULL OR ff_private.ff360_hr_month_review_rollup('00000000-0000-0000-0000-000000000001'::uuid) IS NOT NULL OR ff_private.ff360_institutional_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'Unauthorized scope'; END IF;
 IF EXISTS(SELECT 1 FROM pg_roles r CROSS JOIN pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace WHERE r.rolname IN ('anon','authenticated','service_role') AND ns.nspname='ff_private' AND p.proname IN ('ff360_hr_month_review_totals','ff360_hr_month_review_rollup','ff360_institutional_dev_status') AND has_function_privilege(r.rolname,p.oid,'EXECUTE')) THEN RAISE EXCEPTION 'Unexpected client execute';END IF;
END $qa$;
