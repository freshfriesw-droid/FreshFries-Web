-- Decision 43: private absence preview from the existing comprehensive salary, no posting.
BEGIN;
CREATE FUNCTION kh.ff360_absence_formula(p_comprehensive numeric,p_month date,p_absent_days integer)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
DECLARE days_in_month integer; numerator numeric;
BEGIN
 IF p_comprehensive IS NULL OR p_comprehensive::text IN ('NaN','Infinity','-Infinity') OR p_comprehensive<=0 OR p_month IS NULL OR p_month<>date_trunc('month',p_month)::date OR p_absent_days IS NULL THEN RAISE EXCEPTION 'explicit comprehensive salary, month and absence days required' USING ERRCODE='22023';END IF;
 days_in_month:=(p_month+interval '1 month')::date-p_month;
 IF p_absent_days NOT BETWEEN 0 AND days_in_month THEN RAISE EXCEPTION 'absence outside month' USING ERRCODE='22023';END IF;
 numerator:=p_comprehensive*p_absent_days;
 RETURN jsonb_build_object('decision',43,'month',p_month,'days_in_month',days_in_month,'absent_days',p_absent_days,'numerator',numerator,'denominator',days_in_month,'unrounded_preview',numerator/days_in_month::numeric,'payroll_posted',false,'rounding_policy','not_applied');
END $fn$;
CREATE FUNCTION kh.ff360_employee_absence_preview(p_employee_code text,p_month date,p_absent_days integer)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE s kh."الرواتب_والمكافآت"%ROWTYPE;
BEGIN
 SELECT * INTO STRICT s FROM kh."الرواتب_والمكافآت" WHERE "الرقم_الوظيفي"=p_employee_code;
 IF NOT EXISTS(SELECT 1 FROM kh."الموظفون" e WHERE e."الرقم_الوظيفي"=p_employee_code) THEN RAISE EXCEPTION 'employee source unavailable' USING ERRCODE='22023';END IF;
 RETURN kh.ff360_absence_formula(s."الراتب_الشامل",p_month,p_absent_days)||jsonb_build_object('employee_code',p_employee_code,'salary_basis','existing_comprehensive_salary_reference','requires_attendance_and_payroll_approval',true);
END $fn$;
REVOKE ALL ON FUNCTION kh.ff360_absence_formula(numeric,date,integer),kh.ff360_employee_absence_preview(text,date,integer) FROM PUBLIC,anon,authenticated,service_role;
CREATE VIEW kh.ff360_hr_reference_readiness WITH(security_invoker=true,security_barrier=true) AS
SELECT count(*) employee_records,count(s."الرقم_الوظيفي") salary_reference_records,
 count(*) FILTER(WHERE s."الرقم_الوظيفي" IS NULL) missing_salary_reference,
 count(*) FILTER(WHERE s."الرقم_الوظيفي" IS NOT NULL AND s."الراتب_الشامل">0) positive_comprehensive_reference,
 count(*) FILTER(WHERE s."الرقم_الوظيفي" IS NOT NULL AND nullif(btrim(s."اختيار_الصرف"),'') IS NULL) missing_reward_payment_choice
FROM kh."الموظفون" e LEFT JOIN kh."الرواتب_والمكافآت" s ON s."الرقم_الوظيفي"=e."الرقم_الوظيفي";
REVOKE ALL ON kh.ff360_hr_reference_readiness FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE preview jsonb;
BEGIN
 preview:=kh.ff360_absence_formula(3100,date '2026-01-01',2);IF (preview->>'unrounded_preview')::numeric<>200 OR preview->>'days_in_month'<>'31' OR preview->>'payroll_posted'<>'false' THEN RAISE EXCEPTION '31-day formula failed';END IF;
 preview:=kh.ff360_absence_formula(2800,date '2026-02-01',2);IF (preview->>'unrounded_preview')::numeric<>200 OR preview->>'days_in_month'<>'28' THEN RAISE EXCEPTION '28-day formula failed';END IF;
 preview:=kh.ff360_absence_formula(2900,date '2028-02-01',2);IF (preview->>'unrounded_preview')::numeric<>200 OR preview->>'days_in_month'<>'29' THEN RAISE EXCEPTION 'leap formula failed';END IF;
 preview:=kh.ff360_absence_formula(3000,date '2026-04-01',0);IF (preview->>'unrounded_preview')::numeric<>0 OR preview->>'days_in_month'<>'30' THEN RAISE EXCEPTION 'zero absence formula failed';END IF;
 BEGIN PERFORM kh.ff360_absence_formula(100,date '2026-02-01',29);RAISE EXCEPTION 'excess absence accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM kh.ff360_absence_formula(100,date '2026-02-02',1);RAISE EXCEPTION 'non-month start accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM kh.ff360_absence_formula(NULL,date '2026-02-01',1);RAISE EXCEPTION 'missing salary accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 IF NOT EXISTS(SELECT 1 FROM kh.ff360_hr_reference_readiness WHERE employee_records=32 AND salary_reference_records=31 AND missing_salary_reference=1 AND positive_comprehensive_reference=31 AND missing_reward_payment_choice=28) THEN RAISE EXCEPTION 'reference count mismatch';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) AS roles(role_name) WHERE has_function_privilege(roles.role_name,'kh.ff360_employee_absence_preview(text,date,integer)','EXECUTE') OR has_table_privilege(roles.role_name,'kh.ff360_hr_reference_readiness','SELECT')) THEN RAISE EXCEPTION 'payroll reference exposed';END IF;
END $qa$;
COMMIT;