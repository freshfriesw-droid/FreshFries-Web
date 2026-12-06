-- F9/F11: actionable monthly coverage, separate elapsed/current/future days.
-- Existing global manager-only status route; no data, approval, posting or ACL change.
DO $pre$
BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_hr_month_review_rollup(uuid)'::regprocedure)) <> 'c9cea43eacd8f94316b8dbf81fa98172' THEN RAISE EXCEPTION 'HR rollup baseline changed'; END IF;
END $pre$;
CREATE OR REPLACE FUNCTION ff_private.ff360_hr_month_review_rollup(p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $function$
DECLARE m date; d date; evidence jsonb; integrity text; totals jsonb;
 staff_count bigint; past_expected bigint; future_expected bigint; past_reviewed bigint; today_reviewed bigint; future_reviewed bigint;
BEGIN
 IF p_branch IS NOT NULL OR NOT ff_private.ff360_manager_context(NULL) THEN RETURN NULL; END IF;
 d:=public.ff_business_date(statement_timestamp());
 m:=date_trunc('month',d::timestamp)::date;
 integrity:=coalesce(ff_private.ff360_reference_local_content_integrity()->>'employee','unavailable');
 SELECT coalesce(jsonb_agg(ff_private.ff360_hr_month_evidence_dev(s.branch_id,c.employee_code,m) ORDER BY c.employee_code),'[]'::jsonb) INTO evidence
 FROM ff_private.ff360_hr_identity_candidates c JOIN public.ff_staff s ON s.id=c.staff_id
 WHERE c.state='verified' AND s.active AND s.role<>'driver' AND ff_private.ff360_is_operating_branch(s.branch_id);
 totals:=ff_private.ff360_hr_month_review_totals(m,evidence,integrity);
 staff_count:=(totals->>'eligible_staff')::bigint;
 past_expected:=staff_count*(d-m);
 future_expected:=staff_count*((m+interval '1 month')::date-d-1);
 SELECT count(*) FILTER(WHERE r.work_day<d),count(*) FILTER(WHERE r.work_day=d),count(*) FILTER(WHERE r.work_day>d)
 INTO past_reviewed,today_reviewed,future_reviewed
 FROM ff_private.ff360_hr_identity_candidates c JOIN public.ff_staff s ON s.id=c.staff_id
 JOIN ff_private.ff360_hr_current_day_reviews r ON r.employee_code=c.employee_code AND r.staff_id=s.id AND r.branch_id=s.branch_id
 WHERE c.state='verified' AND s.active AND s.role<>'driver' AND ff_private.ff360_is_operating_branch(s.branch_id)
 AND r.work_day>=m AND r.work_day<m+interval '1 month';
 IF past_reviewed>past_expected OR today_reviewed>staff_count OR future_reviewed>future_expected
 OR past_reviewed+today_reviewed+future_reviewed IS DISTINCT FROM (totals->>'reviewed_days')::bigint
 THEN RAISE EXCEPTION 'Inconsistent calendar partition' USING ERRCODE='22023'; END IF;
 RETURN totals||jsonb_build_object('source','ff360_hr_month_review_rollup','schema_version',1,'mode','development_calendar_coverage_only','scope','global_verified_operating_nondriver_staff','branch_id',NULL,'as_of',statement_timestamp(),'business_day',d,'month_closed',false,'includes_future_days',true,
 'calendar_partition',jsonb_build_object('schema_version',1,'business_day',d,
 'prior_expected',past_expected,'prior_reviewed',past_reviewed,'prior_unreviewed',past_expected-past_reviewed,
 'today_expected',staff_count,'today_reviewed',today_reviewed,'today_unreviewed',staff_count-today_reviewed,
 'future_expected',future_expected,'future_reviewed',future_reviewed,'future_unreviewed',future_expected-future_reviewed));
END $function$;
DO $qa$
DECLARE f oid:='ff_private.ff360_hr_month_review_rollup(uuid)'::regprocedure;
BEGIN
 IF pg_get_userbyid((SELECT proowner FROM pg_proc WHERE oid=f))<>'postgres'
 OR EXISTS(SELECT 1 FROM pg_roles WHERE rolname IN ('anon','authenticated','service_role') AND has_function_privilege(rolname,f,'EXECUTE'))
 OR ff_private.ff360_hr_month_review_rollup(NULL) IS NOT NULL
 OR ff_private.ff360_hr_month_review_rollup('00000000-0000-0000-0000-000000000001'::uuid) IS NOT NULL
 THEN RAISE EXCEPTION 'HR scope or ACL changed'; END IF;
END $qa$;
