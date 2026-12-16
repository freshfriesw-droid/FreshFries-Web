"""F9 scoped worklist on disposable Postgres; no operating data or sessions."""
from pathlib import Path
import re, subprocess, time, json
ROOT=Path(__file__).resolve().parents[1]; PG="ff360-hr-worklist-qa"
def run(*args,input=None):
    return subprocess.run(args,input=input,text=True,check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE).stdout.strip()
def sql(q):return run("docker","exec","-i",PG,"psql","-U","postgres","-d","postgres","-Atq","-v","ON_ERROR_STOP=1",input=q)
src=(ROOT/"supabase/ff360-f9-f11-daily-review-worklist.sql").read_text()
definition=re.search(r"CREATE FUNCTION ff_private\.ff360_hr_day_worklist\([\s\S]*?\$function\$\s*;",src).group()
try:
    run("docker","run","-d","--name",PG,"-e","POSTGRES_PASSWORD=local-worklist-qa-only","mirror.gcr.io/library/postgres:16.11")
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
CREATE FUNCTION ff_private.ff360_is_operating_branch(b uuid) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$SELECT right(b::text,2) IN ('01','02','03')$$;
CREATE FUNCTION ff_private.ff360_manager_context(b uuid) RETURNS boolean LANGUAGE sql STABLE AS $$SELECT coalesce(current_setting('qa.manager',true),'')='true' AND (b IS NULL OR ff_private.ff360_is_operating_branch(b))$$;
INSERT INTO public.ff_staff VALUES
('10000000-0000-4000-8000-000000000011','10000000-0000-4000-8000-000000000001','cashier',true),
('10000000-0000-4000-8000-000000000012','10000000-0000-4000-8000-000000000002','cashier',true),
('10000000-0000-4000-8000-000000000013','10000000-0000-4000-8000-000000000001','driver',true),
('10000000-0000-4000-8000-000000000014','10000000-0000-4000-8000-000000000001','cashier',false),
('10000000-0000-4000-8000-000000000015','10000000-0000-4000-8000-000000000009','cashier',true),
('10000000-0000-4000-8000-000000000016','10000000-0000-4000-8000-000000000001','cashier',true);
INSERT INTO ff_private.ff360_hr_identity_candidates SELECT 'e'||right(id::text,2),id,CASE WHEN right(id::text,2)='16' THEN 'pending_review' ELSE 'verified' END FROM public.ff_staff;
INSERT INTO ff_private.ff360_hr_current_day_reviews SELECT 'e'||right(id::text,2),id,branch_id,'2028-02-01'::date FROM public.ff_staff WHERE right(id::text,2)<>'12';
INSERT INTO ff_private.ff360_hr_current_day_reviews SELECT 'e12',id,branch_id,'2028-02-03'::date FROM public.ff_staff WHERE right(id::text,2)='12';
INSERT INTO ff_private.ff360_hr_current_day_reviews SELECT 'e12',id,branch_id,'2028-02-04'::date FROM public.ff_staff WHERE right(id::text,2)='12';
INSERT INTO ff_private.ff360_hr_current_day_reviews SELECT 'e12',id,'10000000-0000-4000-8000-000000000001'::uuid,'2028-02-02'::date FROM public.ff_staff WHERE right(id::text,2)='12';
"""+definition)
    b=lambda x:"'10000000-0000-4000-8000-00000000000"+str(x)+"'::uuid"
    def read(scope,day="2028-02-03",manager=True):
        return json.loads(sql(f"SET qa.manager='{str(manager).lower()}'; SET qa.day='{day}'; SELECT coalesce(ff_private.ff360_hr_day_worklist({scope}),'null'::jsonb)"))
    for scope,eligible,reviewed in [('NULL',2,[1,0,1]),(b(1),1,[1,0,0]),(b(2),1,[0,0,1]),(b(3),0,[0,0,0])]:
        r=read(scope)
        assert r['eligible_staff']==eligible and [d['reviewed'] for d in r['days']]==reviewed,r
        assert [d['unreviewed'] for d in r['days']]==[eligible-x for x in reviewed]
        assert not r['attendance_approved'] and not r['payroll_approved'] and not r['financial_posting']
        assert len(r['days'])==3 and r['days'][-1]['day']=='2028-02-03'
    assert read('NULL',manager=False) is None and read(b(9)) is None
    assert len(read('NULL','2028-02-29')['days'])==29 and len(read('NULL','2028-03-01')['days'])==1
    print("PASS F9 worklist global/branch/empty scope, date boundaries, pending/inactive/driver/nonoperating/cross-branch exclusion, no approvals; isolated fixture")
finally:
    subprocess.run(["docker","rm","-f",PG],check=False,stdout=subprocess.DEVNULL)
