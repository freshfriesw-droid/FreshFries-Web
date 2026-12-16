"""F9/F11 elapsed day rollup using exact migrated function and existing totals on isolated PostgreSQL."""
from pathlib import Path
import re, subprocess, time, json
ROOT=Path(__file__).resolve().parents[1]
PG="ff360-hr-calendar-partition-qa"
def run(*args,input=None):
    return subprocess.run(args,input=input,text=True,check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE).stdout.strip()
def sql(q):return run("docker","exec","-i",PG,"psql","-U","postgres","-d","postgres","-Atq","-v","ON_ERROR_STOP=1",input=q)
src=(ROOT/"supabase/ff360-f9-f11-elapsed-day-review.sql").read_text()
definition=re.search(r"CREATE OR REPLACE FUNCTION ff_private\.ff360_hr_month_review_rollup\([\s\S]*?\$function\$\s*;",src).group()
old=(ROOT/"supabase/ff360-f9-f11-monthly-evidence-rollup.sql").read_text()
totals=re.search(r"CREATE FUNCTION ff_private\.ff360_hr_month_review_totals\([\s\S]*?\$fn\$\s*;",old).group()
try:
    run("docker","run","-d","--name",PG,"-e","POSTGRES_PASSWORD=local-calendar-qa-only","mirror.gcr.io/library/postgres:16.11")
    for _ in range(60):
        try:run("docker","exec",PG,"pg_isready","-h","127.0.0.1","-U","postgres");break
        except subprocess.CalledProcessError:time.sleep(1)
    else:raise RuntimeError("disposable database unavailable")
    sql("""
CREATE SCHEMA ff_private;
CREATE TABLE public.ff_staff(id uuid PRIMARY KEY,branch_id uuid,role text,active boolean);
CREATE TABLE ff_private.ff360_hr_identity_candidates(employee_code text,staff_id uuid,state text);
CREATE TABLE ff_private.ff360_hr_current_day_reviews(employee_code text,staff_id uuid,branch_id uuid,work_day date);
CREATE FUNCTION public.ff_business_date(t timestamptz) RETURNS date LANGUAGE sql STABLE AS $$SELECT current_setting('qa.day')::date$$;
CREATE FUNCTION ff_private.ff360_manager_context(b uuid) RETURNS boolean LANGUAGE sql STABLE AS $$SELECT coalesce(current_setting('qa.manager',true),'')='true'$$;
CREATE FUNCTION ff_private.ff360_is_operating_branch(b uuid) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$SELECT b='10000000-0000-4000-8000-000000000001'::uuid$$;
CREATE FUNCTION ff_private.ff360_reference_local_content_integrity() RETURNS jsonb LANGUAGE sql AS $$SELECT '{"employee":"matched"}'::jsonb$$;
CREATE FUNCTION ff_private.ff360_hr_month_evidence_dev(b uuid,e text,m date) RETURNS jsonb LANGUAGE sql STABLE AS $$
 SELECT jsonb_build_object('month',m,'reviewed_days',n,'unreviewed_days',days-n,'coverage_complete',n=days,'cross_scope_review_required',false,'salary_reference_present',true,'attendance_approved',false,'payroll_approved',false,'financial_posting',false)
 FROM (SELECT count(*)::int n,(m+interval '1 month')::date-m days FROM ff_private.ff360_hr_current_day_reviews r JOIN ff_private.ff360_hr_identity_candidates c ON c.employee_code=e AND c.staff_id=r.staff_id WHERE r.employee_code=e AND r.branch_id=b AND r.work_day>=m AND r.work_day<m+interval '1 month') q
$$;
INSERT INTO public.ff_staff VALUES
('10000000-0000-4000-8000-000000000011','10000000-0000-4000-8000-000000000001','cashier',true),
('10000000-0000-4000-8000-000000000012','10000000-0000-4000-8000-000000000001','cashier',true),
('10000000-0000-4000-8000-000000000013','10000000-0000-4000-8000-000000000001','driver',true),
('10000000-0000-4000-8000-000000000014','10000000-0000-4000-8000-000000000001','cashier',false);
INSERT INTO ff_private.ff360_hr_identity_candidates SELECT 'e'||right(id::text,2),id,'verified' FROM public.ff_staff;
INSERT INTO ff_private.ff360_hr_current_day_reviews SELECT 'e11',id,branch_id,d::date FROM public.ff_staff CROSS JOIN (VALUES('2028-02-01'),('2028-02-03'),('2028-02-10')) q(d) WHERE right(id::text,2)='11';
INSERT INTO ff_private.ff360_hr_current_day_reviews SELECT 'e'||right(id::text,2),id,branch_id,'2028-02-02'::date FROM public.ff_staff WHERE right(id::text,2) IN ('13','14');
INSERT INTO ff_private.ff360_hr_current_day_reviews SELECT 'e12',id,'10000000-0000-4000-8000-000000000002'::uuid,'2028-02-02'::date FROM public.ff_staff WHERE right(id::text,2)='12';
"""+totals+definition)
    def check(day,expected):
        p=json.loads(sql(f"SET qa.manager='true';SET qa.day='{day}';SELECT ff_private.ff360_hr_month_review_rollup(NULL)"))
        q=p["calendar_partition"]
        assert p["eligible_staff"]==2 and p["reviewed_days"]==3
        assert [q[k] for k in ("prior_expected","prior_reviewed","today_expected","today_reviewed","future_expected","future_reviewed")]==expected,q
        assert all(q[k+"_expected"]-q[k+"_reviewed"]==q[k+"_unreviewed"] for k in ("prior","today","future"))
        assert p["payroll_approved"] is False and p["financial_posting"] is False
    check("2028-02-03",[4,1,2,1,52,1])
    check("2028-02-01",[0,0,2,1,56,2])
    check("2028-02-29",[56,3,2,0,0,0])
    assert sql("SET qa.manager='false';SELECT ff_private.ff360_hr_month_review_rollup(NULL) IS NULL")=="t"
    assert sql("SET qa.manager='true';SELECT ff_private.ff360_hr_month_review_rollup('10000000-0000-4000-8000-000000000001') IS NULL")=="t"
    sql("UPDATE public.ff_staff SET active=false")
    z=json.loads(sql("SET qa.manager='true';SET qa.day='2028-02-03';SELECT ff_private.ff360_hr_month_review_rollup(NULL)"))
    assert z["eligible_staff"]==0 and z["calendar_partition"]["prior_unreviewed"]==0 and z["calendar_partition"]["future_expected"]==0
    print("PASS F9/F11 elapsed/current/future coverage, leap-month boundaries, empty set, driver/inactive/cross-branch exclusion, global-only scope; isolated fixture")
finally:
    subprocess.run(["docker","rm","-f",PG],check=False,stdout=subprocess.DEVNULL)
