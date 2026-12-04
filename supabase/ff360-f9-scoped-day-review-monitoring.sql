-- Applied migration 20261204071500
-- F9/F11: scoped review monitoring, not actual attendance, leave approval or payroll.
-- Existing manager authorization is retained and strengthened at INSERT; no client grant or HR data changes.
-- Recovery baseline: previous ff360_hr_day_review_guard and ff360_institutional_dev_status definitions in migration history.
CREATE OR REPLACE FUNCTION ff_private.ff360_hr_day_review_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE prior ff_private.ff360_hr_day_reviews%ROWTYPE;
BEGIN
 IF NOT ff_private.ff360_manager_context(NEW.branch_id) OR NEW.reviewed_by IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'authorized manager review required' USING ERRCODE='42501';END IF;
 IF NEW.request_hash IS DISTINCT FROM encode(extensions.digest(jsonb_build_object('branch',NEW.branch_id,'employee',NEW.employee_code,'day',NEW.work_day,'status',NEW.day_status,'evidence',btrim(NEW.evidence_ref),'approval',btrim(NEW.approval_ref),'supersedes',NEW.supersedes)::text,'sha256'),'hex') THEN RAISE EXCEPTION 'review request hash mismatch' USING ERRCODE='23514';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-hr-day:'||NEW.employee_code||':'||NEW.work_day::text,0));
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_hr_identity_candidates c JOIN public.ff_staff s ON s.id=c.staff_id WHERE c.employee_code=NEW.employee_code AND c.state='verified' AND c.staff_id=NEW.staff_id AND s.active AND s.branch_id=NEW.branch_id AND s.role<>'driver') OR NOT ff_private.ff360_is_operating_branch(NEW.branch_id) THEN RAISE EXCEPTION 'verified non-driver staff assignment required' USING ERRCODE='42501';END IF;
 IF NEW.work_day>public.ff_business_date(now()) OR NEW.work_day<date '2020-01-01' THEN RAISE EXCEPTION 'invalid review day' USING ERRCODE='22023';END IF;
 IF NEW.supersedes IS NOT NULL THEN
 SELECT * INTO prior FROM ff_private.ff360_hr_day_reviews WHERE id=NEW.supersedes FOR UPDATE;
 IF NOT FOUND OR ROW(prior.employee_code,prior.work_day,prior.staff_id,prior.branch_id) IS DISTINCT FROM ROW(NEW.employee_code,NEW.work_day,NEW.staff_id,NEW.branch_id) OR EXISTS(SELECT 1 FROM ff_private.ff360_hr_day_reviews WHERE supersedes=prior.id) THEN RAISE EXCEPTION 'review correction must supersede current same-day evidence' USING ERRCODE='22023';END IF;
 END IF;
 RETURN NEW;
END $function$
;
CREATE VIEW ff_private.ff360_hr_day_review_rollup WITH (security_invoker=true) AS
SELECT r.branch_id,count(*) AS review_records,count(*) FILTER(WHERE x.id IS NULL) AS current_days,count(*) FILTER(WHERE x.id IS NOT NULL) AS superseded_records,
 count(*) FILTER(WHERE x.id IS NULL AND r.day_status='present') AS present_review,
 count(*) FILTER(WHERE x.id IS NULL AND r.day_status='absence_review') AS absence_review,
 count(*) FILTER(WHERE x.id IS NULL AND r.day_status='leave_review') AS leave_review,
 count(*) FILTER(WHERE x.id IS NULL AND r.day_status='rest_day_review') AS rest_day_review
FROM ff_private.ff360_hr_day_reviews r LEFT JOIN ff_private.ff360_hr_day_reviews x ON x.supersedes=r.id
GROUP BY r.branch_id;
REVOKE ALL ON ff_private.ff360_hr_day_review_rollup FROM PUBLIC,anon,authenticated,service_role;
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
 'hr_day_review',(SELECT jsonb_build_object('source','ff360_hr_day_review_rollup','mode','development_day_review_only','branch_id',p_branch,'review_records',coalesce(sum(r.review_records),0),'current_days',coalesce(sum(r.current_days),0),'superseded_records',coalesce(sum(r.superseded_records),0),'present_review',coalesce(sum(r.present_review),0),'absence_review',coalesce(sum(r.absence_review),0),'leave_review',coalesce(sum(r.leave_review),0),'rest_day_review',coalesce(sum(r.rest_day_review),0)) FROM ff_private.ff360_hr_day_review_rollup r JOIN branches b ON b.id=r.branch_id),
 'hr',CASE WHEN p_branch IS NULL THEN (SELECT jsonb_build_object('scope','global_identity_review_only','candidates',candidates,'verified',verified,'pending',pending,'profile_candidates',profile_candidates,'staff_candidates',staff_candidates) FROM ff_private.ff360_hr_identity_review_status) ELSE NULL END)
 INTO result;
 RETURN result || jsonb_build_object('material_reference_preview',CASE WHEN p_branch IS NULL THEN (SELECT jsonb_build_object('source_at',s.source_at,'source_hash',s.source_hash,'snapshot',s.snapshot) FROM ff_private.ff360_material_reference_snapshots s ORDER BY s.source_at DESC,s.source_hash LIMIT 1) ELSE NULL END);
END $function$
;
-- Exercise the identical rollup query on synthetic isolated rows, no staff/account/session impersonation.
CREATE TEMP TABLE ff360_hr_review_qa_fixture(id uuid PRIMARY KEY,supersedes uuid UNIQUE,branch_id uuid NOT NULL,day_status text NOT NULL) ON COMMIT DROP;
INSERT INTO ff360_hr_review_qa_fixture VALUES
('00000000-0000-4000-8000-000000000001',NULL,'00000000-0000-4000-8000-000000000011','absence_review'),
('00000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000011','present'),
('00000000-0000-4000-8000-000000000003',NULL,'00000000-0000-4000-8000-000000000011','leave_review'),
('00000000-0000-4000-8000-000000000004',NULL,'00000000-0000-4000-8000-000000000012','absence_review'),
('00000000-0000-4000-8000-000000000005',NULL,'00000000-0000-4000-8000-000000000012','rest_day_review');
CREATE TEMP VIEW ff360_hr_review_qa_rollup AS
SELECT r.branch_id,count(*) AS review_records,count(*) FILTER(WHERE x.id IS NULL) AS current_days,count(*) FILTER(WHERE x.id IS NOT NULL) AS superseded_records,
 count(*) FILTER(WHERE x.id IS NULL AND r.day_status='present') AS present_review,
 count(*) FILTER(WHERE x.id IS NULL AND r.day_status='absence_review') AS absence_review,
 count(*) FILTER(WHERE x.id IS NULL AND r.day_status='leave_review') AS leave_review,
 count(*) FILTER(WHERE x.id IS NULL AND r.day_status='rest_day_review') AS rest_day_review
FROM pg_temp.ff360_hr_review_qa_fixture r LEFT JOIN pg_temp.ff360_hr_review_qa_fixture x ON x.supersedes=r.id
GROUP BY r.branch_id;
DO $qa$
DECLARE a record;b record;rejected boolean:=false;hits int:=0;before_count bigint;
BEGIN
 SELECT * INTO STRICT a FROM pg_temp.ff360_hr_review_qa_rollup WHERE branch_id='00000000-0000-4000-8000-000000000011';
 SELECT * INTO STRICT b FROM pg_temp.ff360_hr_review_qa_rollup WHERE branch_id='00000000-0000-4000-8000-000000000012';
 IF a.review_records<>3 OR a.current_days<>2 OR a.superseded_records<>1 THEN RAISE EXCEPTION 'revision partition mismatch';END IF;hits:=hits+1;
 IF a.present_review<>1 OR a.absence_review<>0 OR a.leave_review<>1 OR a.rest_day_review<>0 THEN RAISE EXCEPTION 'corrected absence incorrectly counted';END IF;hits:=hits+1;
 IF b.review_records<>2 OR b.current_days<>2 OR b.superseded_records<>0 OR b.absence_review<>1 OR b.rest_day_review<>1 OR b.present_review<>0 THEN RAISE EXCEPTION 'branch isolation mismatch';END IF;hits:=hits+1;
 IF EXISTS(SELECT 1 FROM pg_temp.ff360_hr_review_qa_rollup WHERE current_days<>present_review+absence_review+leave_review+rest_day_review OR review_records<>current_days+superseded_records) THEN RAISE EXCEPTION 'status partition mismatch';END IF;hits:=hits+1;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_hr_day_review_rollup WHERE current_days<>present_review+absence_review+leave_review+rest_day_review OR review_records<>current_days+superseded_records) THEN RAISE EXCEPTION 'actual review partition mismatch';END IF;hits:=hits+1;
 IF ff_private.ff360_institutional_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'unbound envelope allowed';END IF;hits:=hits+1;
 SELECT count(*) INTO before_count FROM ff_private.ff360_hr_day_reviews;
 BEGIN
 INSERT INTO ff_private.ff360_hr_day_reviews(request_id,request_hash,employee_code,staff_id,branch_id,work_day,day_status,evidence_ref,approval_ref,reviewed_by)
 VALUES(gen_random_uuid(),repeat('0',64),'QA-INVALID-IDENTITY',gen_random_uuid(),gen_random_uuid(),current_date,'present','QA evidence','QA approval',gen_random_uuid());
 EXCEPTION WHEN insufficient_privilege THEN rejected:=true;END;
 IF NOT rejected OR (SELECT count(*) FROM ff_private.ff360_hr_day_reviews)<>before_count THEN RAISE EXCEPTION 'unauthorized insert allowed';END IF;hits:=hits+1;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) r WHERE has_table_privilege(r,'ff_private.ff360_hr_day_review_rollup','SELECT') OR has_function_privilege(r,'ff_private.ff360_hr_day_review_guard()','EXECUTE')) THEN RAISE EXCEPTION 'client access grant';END IF;hits:=hits+1;
 IF hits<>8 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;
DROP VIEW pg_temp.ff360_hr_review_qa_rollup;

