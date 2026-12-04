-- Applied migration 20261204093719
-- F9: decision 43 monthly absence evidence readiness; no payroll posting or approval.
CREATE FUNCTION ff_private.ff360_hr_month_coverage(p_month date,p_days jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $f$
DECLARE n integer; reviewed integer; missing integer; absent integer; invalid integer; duplicates integer;
BEGIN
 IF p_month IS NULL OR NOT isfinite(p_month) OR p_month<>date_trunc('month',p_month::timestamp)::date OR p_month<date '2020-01-01' OR p_month>date '9999-11-01' OR jsonb_typeof(p_days) IS DISTINCT FROM 'array' THEN
  RAISE EXCEPTION 'valid calendar month and explicit day reviews required' USING ERRCODE='22023';
 END IF;
 n:=((p_month+interval '1 month')::date-p_month);
 SELECT count(*),count(*) FILTER(WHERE status='absence_review'),count(*) FILTER(WHERE day IS NULL OR day<p_month OR day>=p_month+interval '1 month' OR status IS NULL OR status NOT IN ('present','absence_review','leave_review','rest_day_review')),count(*)-count(DISTINCT day)
 INTO reviewed,absent,invalid,duplicates
 FROM jsonb_to_recordset(p_days) x(day date,status text);
 IF invalid<>0 OR duplicates<>0 THEN RAISE EXCEPTION 'invalid or duplicate day review' USING ERRCODE='22023'; END IF;
 missing:=n-reviewed;
 RETURN jsonb_build_object('month',p_month,'calendar_days',n,'reviewed_days',reviewed,'unreviewed_days',missing,'absence_review_days',absent,'coverage_complete',missing=0,'attendance_approved',false,'payroll_approved',false,'financial_posting',false);
END $f$;
REVOKE ALL ON FUNCTION ff_private.ff360_hr_month_coverage(date,jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_hr_month_evidence_dev(p_branch uuid,p_employee text,p_month date)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE staff_key uuid; rev bigint; salary_ready boolean:=false; days jsonb; evidence jsonb; result jsonb; cross_scope boolean;
BEGIN
 IF p_branch IS NULL OR NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'manager review scope required' USING ERRCODE='42501';END IF;
 IF p_employee IS NULL OR p_month IS NULL OR NOT isfinite(p_month) OR p_month<>date_trunc('month',p_month::timestamp)::date OR p_month<date '2020-01-01' OR p_month>date_trunc('month',public.ff_business_date(now())::timestamp)::date THEN RAISE EXCEPTION 'valid employee and calendar month required' USING ERRCODE='22023';END IF;
 SELECT c.staff_id INTO staff_key FROM ff_private.ff360_hr_identity_candidates c JOIN public.ff_staff s ON s.id=c.staff_id WHERE c.employee_code=p_employee AND c.state='verified' AND s.active AND s.branch_id=p_branch AND s.role<>'driver';
 IF NOT FOUND THEN RAISE EXCEPTION 'verified staff assignment required' USING ERRCODE='42501';END IF;
 SELECT r.source_revision,CASE WHEN jsonb_typeof(r.salary_reference->'comprehensive_salary')='number' THEN (r.salary_reference->>'comprehensive_salary')::numeric>0 ELSE false END
 INTO rev,salary_ready FROM ff_private.ff360_employee_master_refs r JOIN ff_private.ff360_employee_sync_state st ON st.singleton AND st.revision=r.source_revision WHERE r.employee_code=p_employee AND r.source_present;
 SELECT EXISTS(SELECT 1 FROM ff_private.ff360_hr_current_day_reviews r WHERE r.employee_code=p_employee AND r.work_day>=p_month AND r.work_day<p_month+interval '1 month' AND (r.branch_id IS DISTINCT FROM p_branch OR r.staff_id IS DISTINCT FROM staff_key)) INTO cross_scope;
 SELECT coalesce(jsonb_agg(jsonb_build_object('day',r.work_day,'status',r.day_status) ORDER BY r.work_day,r.id),'[]'::jsonb),
 coalesce(jsonb_agg(jsonb_build_object('id',r.id,'hash',r.request_hash) ORDER BY r.work_day,r.id),'[]'::jsonb)
 INTO days,evidence FROM ff_private.ff360_hr_current_day_reviews r WHERE r.employee_code=p_employee AND r.staff_id=staff_key AND r.branch_id=p_branch AND r.work_day>=p_month AND r.work_day<p_month+interval '1 month';
 result:=ff_private.ff360_hr_month_coverage(p_month,days);
 RETURN result||jsonb_build_object('employee_code',p_employee,'branch_id',p_branch,'source_revision',rev,'salary_reference_present',coalesce(salary_ready,false),'cross_scope_review_required',cross_scope,'month_closed',p_month+interval '1 month'<=public.ff_business_date(now()),'evidence_fingerprint',encode(extensions.digest(jsonb_build_object('employee',p_employee,'branch',p_branch,'month',p_month,'source_revision',rev,'reviews',evidence)::text,'sha256'),'hex'),'requires_explicit_attendance_and_payroll_approval',true,'decision',43);
END $f$;
REVOKE ALL ON FUNCTION ff_private.ff360_hr_month_evidence_dev(uuid,text,date) FROM PUBLIC,anon,authenticated,service_role;
DO $test$
DECLARE r jsonb; d jsonb; denied boolean:=false;
BEGIN
 r:=ff_private.ff360_hr_month_coverage('2024-02-01','[]');
 IF (r->>'calendar_days')::integer<>29 OR (r->>'unreviewed_days')::integer<>29 OR (r->>'absence_review_days')::integer<>0 OR (r->>'coverage_complete')::boolean THEN RAISE EXCEPTION 'empty leap month coverage failed';END IF;
 r:=ff_private.ff360_hr_month_coverage('2025-02-01','[{"day":"2025-02-01","status":"absence_review"},{"day":"2025-02-02","status":"leave_review"},{"day":"2025-02-03","status":"rest_day_review"}]');
 IF (r->>'calendar_days')::integer<>28 OR (r->>'reviewed_days')::integer<>3 OR (r->>'absence_review_days')::integer<>1 OR (r->>'unreviewed_days')::integer<>25 THEN RAISE EXCEPTION 'partial month failed';END IF;
 SELECT jsonb_agg(jsonb_build_object('day',x::date,'status','present')) INTO d FROM generate_series('2026-04-01'::date,'2026-04-30'::date,'1 day') x;
 r:=ff_private.ff360_hr_month_coverage('2026-04-01',d);
 IF NOT (r->>'coverage_complete')::boolean OR (r->>'attendance_approved')::boolean OR (r->>'payroll_approved')::boolean OR (r->>'financial_posting')::boolean THEN RAISE EXCEPTION 'coverage must not approve payroll';END IF;
 BEGIN PERFORM ff_private.ff360_hr_month_coverage('2026-04-01','[{"day":"2026-04-01","status":"present"},{"day":"2026-04-01","status":"absence_review"}]'); RAISE EXCEPTION 'duplicate accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_hr_month_coverage('2026-04-01','[{"day":"2026-05-01","status":"present"}]'); RAISE EXCEPTION 'outside month accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_hr_month_coverage('2026-04-01','[{"day":"2026-04-01","status":"unknown"}]'); RAISE EXCEPTION 'unknown status accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_hr_month_coverage('2026-04-02','[]'); RAISE EXCEPTION 'non-month start accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_hr_month_evidence_dev(NULL,'FF-EMP-0000','2026-04-01');EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;
 IF NOT denied THEN RAISE EXCEPTION 'unbound session accepted';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) a WHERE has_function_privilege(a,'ff_private.ff360_hr_month_coverage(date,jsonb)','EXECUTE') OR has_function_privilege(a,'ff_private.ff360_hr_month_evidence_dev(uuid,text,date)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client execute grant';END IF;
END $test$;
