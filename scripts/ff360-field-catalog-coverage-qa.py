"""F12 current acceptance catalog; isolated disposable PostgreSQL only."""
from pathlib import Path
import re, subprocess, time
ROOT=Path(__file__).resolve().parents[1]
PG="ff360-field-coverage-qa"
def run(*args,input=None):
    return subprocess.run(args,input=input,text=True,check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE).stdout.strip()
def sql(q):return run("docker","exec","-i",PG,"psql","-U","postgres","-d","postgres","-Atq","-v","ON_ERROR_STOP=1",input=q)
src=(ROOT/"supabase/ff360-f12-field-catalog-coverage.sql").read_text()
defs=re.findall(r"CREATE OR REPLACE FUNCTION public\.ff47_test_run_(?:detail|set_state)\([\s\S]*?\$function\$\s*;",src)
assert len(defs)==2,len(defs)
try:
    run("docker","run","-d","--name",PG,"-e","POSTGRES_PASSWORD=local-coverage-qa-only","mirror.gcr.io/library/postgres:16.11")
    for _ in range(60):
        try:run("docker","exec",PG,"pg_isready","-h","127.0.0.1","-U","postgres");break
        except subprocess.CalledProcessError:time.sleep(1)
    else:raise RuntimeError("disposable database unavailable")
    sql("""
CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
CREATE FUNCTION public.ff_step12_session_valid() RETURNS boolean LANGUAGE sql STABLE AS $$SELECT coalesce(current_setting('qa.valid',true),'')='true'$$;
CREATE TABLE public.ff_profiles(user_id uuid PRIMARY KEY,role text,active boolean);
CREATE TABLE public.ff47_test_catalog(test_key text PRIMARY KEY,sort_order int,category_name text,title text,expected text,priority text,active boolean);
CREATE TABLE public.ff47_test_runs(id uuid PRIMARY KEY,release_version text,title text,state text,created_at timestamptz DEFAULT now(),updated_at timestamptz,completed_at timestamptz);
CREATE TABLE public.ff47_test_run_cases(run_id uuid,test_key text,sort_order int,category_name text,title text,expected text,priority text,state text,notes text,tested_at timestamptz,PRIMARY KEY(run_id,test_key));
CREATE TABLE public.ff47_test_audit(id bigint GENERATED ALWAYS AS IDENTITY,run_id uuid,action text,actor_id uuid,test_key text,old_state text,new_state text,changed_at timestamptz DEFAULT now());
INSERT INTO public.ff_profiles VALUES('10000000-0000-4000-8000-000000000001','manager',true);
INSERT INTO public.ff47_test_catalog VALUES('a',1,'group','A','expected A','P0',true),('b',2,'group','B','expected B','P0',true),('c',3,'group','C','expected C','P1',false);
INSERT INTO public.ff47_test_runs(id,release_version,title,state) VALUES('10000000-0000-4000-8000-000000000002','QA','QA','in_progress');
INSERT INTO public.ff47_test_run_cases(run_id,test_key,sort_order,category_name,title,expected,priority,state) SELECT '10000000-0000-4000-8000-000000000002',test_key,sort_order,category_name,title,expected,priority,'passed' FROM public.ff47_test_catalog WHERE test_key='a';
"""+"\n".join(defs))
    auth="SET request.jwt.claim.sub='10000000-0000-4000-8000-000000000001'; SET qa.valid='true'; "
    rid="'10000000-0000-4000-8000-000000000002'"
    def assert_coverage(a,m,c,r):
        import json
        assert json.loads(sql(auth+f"SELECT public.ff47_test_run_detail({rid})->'catalog_coverage'"))==dict(active=a,missing=m,changed=c,retired=r)
    def deny(state):
        sql(auth+f"""DO $$ BEGIN PERFORM public.ff47_test_run_set_state({rid},'completed'); RAISE EXCEPTION 'unexpected allow'; EXCEPTION WHEN SQLSTATE '{state}' THEN NULL; END $$;""")
    assert_coverage(2,1,0,0);deny('55000')
    sql(f"INSERT INTO public.ff47_test_run_cases(run_id,test_key,sort_order,category_name,title,expected,priority,state) SELECT {rid},test_key,sort_order,category_name,title,expected,priority,'passed' FROM public.ff47_test_catalog WHERE test_key='b'")
    assert_coverage(2,0,0,0)
    sql("UPDATE public.ff47_test_catalog SET expected='revised' WHERE test_key='b'")
    assert_coverage(2,0,1,0);deny('55000')
    sql("UPDATE public.ff47_test_catalog SET expected='expected B',active=false WHERE test_key='b'")
    assert_coverage(1,0,0,1);deny('55000')
    sql("UPDATE public.ff47_test_catalog SET active=true WHERE test_key='b'")
    sql("UPDATE public.ff47_test_run_cases SET state='not_tested' WHERE test_key='b'")
    assert_coverage(2,0,0,0);deny('P0001')
    sql("UPDATE public.ff47_test_run_cases SET state='passed' WHERE test_key='b'")
    sql(auth+f"SELECT public.ff47_test_run_set_state({rid},'completed')")
    assert sql("SELECT state FROM public.ff47_test_runs")=="completed"
    assert sql("SELECT count(*) FROM public.ff47_test_audit")=="1"
    sql(f"DO $$ BEGIN PERFORM public.ff47_test_run_detail({rid}); RAISE EXCEPTION 'unexpected allow'; EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;")
    sql(f"DO $$ BEGIN PERFORM public.ff47_test_run_set_state({rid},'in_progress'); RAISE EXCEPTION 'unexpected allow'; EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;")
    print("PASS F12 current catalog coverage, missing/changed/retired rejection, untested denial, valid completion, audit and anonymous rejection; isolated fixture only",flush=True)
finally:
    subprocess.run(["docker","rm","-f",PG],check=False,stdout=subprocess.DEVNULL)
