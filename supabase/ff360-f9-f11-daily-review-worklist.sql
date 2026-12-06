-- F9/F11 D43: daily review worklist using existing manager-only A08 scope.
-- No attendance, payroll, balance, data or existing grant change.
DO $pre$ BEGIN
 IF md5(pg_get_functiondef('ff_private.ff360_institutional_dev_status(uuid)'::regprocedure)) <> '854a72aeb30a183423923041d297a5ba' OR to_regprocedure('ff_private.ff360_hr_day_worklist(uuid)') IS NOT NULL THEN RAISE EXCEPTION 'HR worklist baseline changed'; END IF;
END $pre$;
CREATE FUNCTION ff_private.ff360_hr_day_worklist(p_branch uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $function$
DECLARE d date; m date; n bigint; items jsonb; invalid bigint;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RETURN NULL; END IF;
 d:=public.ff_business_date(statement_timestamp());m:=date_trunc('month',d::timestamp)::date;
 WITH roster AS MATERIALIZED (
  SELECT c.employee_code,s.id staff_id,s.branch_id FROM ff_private.ff360_hr_identity_candidates c
  JOIN public.ff_staff s ON s.id=c.staff_id
  WHERE c.state='verified' AND s.active AND s.role<>'driver' AND ff_private.ff360_is_operating_branch(s.branch_id)
  AND (p_branch IS NULL OR s.branch_id=p_branch)
 ), daily AS (
  SELECT day::date AS work_day,(SELECT count(*) FROM roster) AS expected,
    (SELECT count(*) FROM roster e JOIN ff_private.ff360_hr_current_day_reviews r ON r.employee_code=e.employee_code AND r.staff_id=e.staff_id AND r.branch_id=e.branch_id AND r.work_day=day::date) AS reviewed
  FROM generate_series(m::timestamp,d::timestamp,interval '1 day') day
 )
 SELECT coalesce(max(expected),0),coalesce(jsonb_agg(jsonb_build_object('day',work_day,'expected',expected,'reviewed',reviewed,'unreviewed',expected-reviewed) ORDER BY work_day),'[]'::jsonb),count(*) FILTER(WHERE reviewed>expected)
 INTO n,items,invalid FROM daily;
 IF invalid<>0 OR jsonb_array_length(items)<>d-m+1 THEN RAISE EXCEPTION 'Inconsistent HR worklist' USING ERRCODE='22023';END IF;
 RETURN jsonb_build_object('source','ff360_hr_day_worklist','schema_version',1,'mode','current_roster_review_worklist_only','scope','operating_branches_only','branch_id',p_branch,'as_of',statement_timestamp(),'business_day',d,'month',m,'eligible_staff',n,'days',items,'attendance_approved',false,'payroll_approved',false,'financial_posting',false);
END $function$;
REVOKE ALL ON FUNCTION ff_private.ff360_hr_day_worklist(uuid) FROM PUBLIC,anon,authenticated,service_role;
DO $patch$
DECLARE f oid:='ff_private.ff360_institutional_dev_status(uuid)'::regprocedure; before_def text; after_def text; before_acl aclitem[]; before_owner oid;
BEGIN
 SELECT pg_get_functiondef(oid),proacl,proowner INTO before_def,before_acl,before_owner FROM pg_proc WHERE oid=f;
 IF strpos(before_def,'''hr_month_review'',ff_private.ff360_hr_month_review_rollup(p_branch),')=0 THEN RAISE EXCEPTION 'Missing existing A08 anchor';END IF;
 after_def:=replace(before_def,'''hr_month_review'',ff_private.ff360_hr_month_review_rollup(p_branch),','''hr_month_review'',ff_private.ff360_hr_month_review_rollup(p_branch),''hr_day_worklist'',ff_private.ff360_hr_day_worklist(p_branch),');
 EXECUTE after_def;
 IF NOT EXISTS(SELECT 1 FROM pg_proc WHERE oid=f AND proacl IS NOT DISTINCT FROM before_acl AND proowner=before_owner AND pg_get_functiondef(oid)=after_def) THEN RAISE EXCEPTION 'A08 source or ACL mismatch';END IF;
END $patch$;
DO $qa$
BEGIN
 IF ff_private.ff360_hr_day_worklist(NULL) IS NOT NULL OR ff_private.ff360_hr_day_worklist('00000000-0000-0000-0000-000000000001') IS NOT NULL OR EXISTS(SELECT 1 FROM pg_roles WHERE rolname IN ('anon','authenticated','service_role') AND has_function_privilege(rolname,'ff_private.ff360_hr_day_worklist(uuid)','EXECUTE')) THEN RAISE EXCEPTION 'Unexpected worklist permission';END IF;
END $qa$;
