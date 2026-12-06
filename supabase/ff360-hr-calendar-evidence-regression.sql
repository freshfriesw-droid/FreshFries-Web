-- F9 D43: regression of existing private calendar evidence and aggregation only.
-- Synthetic dates and JSON; no employee records, salaries, postings or approvals written.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $qa$
DECLARE m date; expected int; coverage jsonb; days jsonb; totals jsonb; v jsonb; denied int:=0; i int;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'QA only';END IF;
 FOR m,expected IN SELECT * FROM (VALUES(date '2025-02-01',28),(date '2024-02-01',29),(date '2026-04-01',30),(date '2026-12-01',31)) q LOOP
  coverage:=ff_private.ff360_hr_month_coverage(m,'[]');
  IF (coverage->>'calendar_days')::int<>expected OR (coverage->>'unreviewed_days')::int<>expected OR coverage->'coverage_complete' IS DISTINCT FROM 'false'::jsonb THEN RAISE EXCEPTION 'Empty calendar mismatch %',m;END IF;
  SELECT jsonb_agg(jsonb_build_object('day',(m+j),'status',CASE WHEN j=0 THEN 'absence_review' ELSE 'present' END) ORDER BY j) INTO days FROM generate_series(0,expected-1) j;
  coverage:=ff_private.ff360_hr_month_coverage(m,days);
  IF (coverage->>'reviewed_days')::int<>expected OR (coverage->>'absence_review_days')::int<>1 OR coverage->'coverage_complete' IS DISTINCT FROM 'true'::jsonb OR coverage->'attendance_approved' IS DISTINCT FROM 'false'::jsonb OR coverage->'payroll_approved' IS DISTINCT FROM 'false'::jsonb OR coverage->'financial_posting' IS DISTINCT FROM 'false'::jsonb THEN RAISE EXCEPTION 'Complete calendar mismatch %',m;END IF;
 END LOOP;
 m:=date '2026-12-01';
 FOR i IN 1..4 LOOP
  BEGIN
   CASE i
    WHEN 1 THEN PERFORM ff_private.ff360_hr_month_coverage(m,'[{"day":"2026-12-01","status":"present"},{"day":"2026-12-01","status":"absence_review"}]');
    WHEN 2 THEN PERFORM ff_private.ff360_hr_month_coverage(m,'[{"day":"2026-11-30","status":"present"}]');
    WHEN 3 THEN PERFORM ff_private.ff360_hr_month_coverage(m,'[{"day":"2026-12-01","status":"approved"}]');
    WHEN 4 THEN PERFORM ff_private.ff360_hr_month_coverage(m+1,'[]');
   END CASE;
   RAISE EXCEPTION 'Invalid review accepted %',i;
  EXCEPTION WHEN invalid_parameter_value THEN denied:=denied+1;END;
 END LOOP;
 v:=ff_private.ff360_hr_month_coverage(m,'[{"day":"2026-12-01","status":"absence_review"}]')||'{"cross_scope_review_required":false,"salary_reference_present":true}'::jsonb;
 totals:=ff_private.ff360_hr_month_review_totals(m,jsonb_build_array(v),'matched');
 IF (totals->>'expected_day_reviews')::int<>31 OR (totals->>'reviewed_days')::int<>1 OR (totals->>'unreviewed_days')::int<>30 OR (totals->>'salary_reference_present_staff')::int<>1 OR totals->'payroll_approved' IS DISTINCT FROM 'false'::jsonb THEN RAISE EXCEPTION 'Matched totals mismatch';END IF;
 FOR i IN 1..2 LOOP
  totals:=ff_private.ff360_hr_month_review_totals(m,jsonb_build_array(v),CASE WHEN i=1 THEN 'inconsistent' ELSE 'unavailable' END);
  IF totals->'salary_reference_present_staff' IS DISTINCT FROM 'null'::jsonb OR totals->'salary_reference_missing_staff' IS DISTINCT FROM 'null'::jsonb THEN RAISE EXCEPTION 'Unverified salary counts exposed';END IF;
 END LOOP;
 FOR i IN 1..3 LOOP
  BEGIN
   PERFORM ff_private.ff360_hr_month_review_totals(m,jsonb_build_array(v||CASE i WHEN 1 THEN '{"reviewed_days":31}'::jsonb WHEN 2 THEN '{"payroll_approved":true}'::jsonb ELSE '{"financial_posting":true}'::jsonb END),'matched');
   RAISE EXCEPTION 'Contradictory aggregate accepted %',i;
  EXCEPTION WHEN invalid_parameter_value THEN denied:=denied+1;END;
 END LOOP;
 IF denied<>7 OR has_function_privilege('authenticated','ff_private.ff360_hr_month_coverage(date,jsonb)','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_hr_month_review_totals(date,jsonb,text)','EXECUTE') THEN RAISE EXCEPTION 'HR evidence regression mismatch';END IF;
END $qa$;
ROLLBACK;
-- Coverage evidence is not attendance approval, payroll approval, salary calculation or payment.
