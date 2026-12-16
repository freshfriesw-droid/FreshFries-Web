"""F12 write session rechecks on isolated disposable PostgreSQL; no live data."""
from pathlib import Path
import json, subprocess, time
ROOT=Path(__file__).resolve().parents[1]
PG="ff360-ff47-write-session-qa"
M="10000000-0000-4000-8000-000000000001"
S="10000000-0000-4000-8000-000000000002"
R="10000000-0000-4000-8000-000000000003"
def run(*args,input=None):
    return subprocess.run(args,input=input,text=True,check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE).stdout.strip()
cmd=["docker","exec","-i",PG,"psql","-U","postgres","-d","postgres","-Atq","-v","ON_ERROR_STOP=1"]
def sql(q):return run(*cmd,input=q)
auth="SET request.jwt.claims='"+json.dumps({"sub":M,"session_id":S})+"'; "
fixture=json.loads((ROOT/"qa/ff360-ff47-write-session-baseline.json").read_text())
migration=(ROOT/"supabase/ff360-f12-ff47-write-session-recheck.sql").read_text()
def restore():
    sql(f"INSERT INTO auth.sessions(id,user_id,created_at) VALUES('{S}','{M}',now()) ON CONFLICT(id) DO NOTHING")
def snapshot():
    return sql("SELECT jsonb_build_object('runs',(SELECT jsonb_agg(to_jsonb(t) ORDER BY id) FROM public.ff47_test_runs t),'cases',(SELECT jsonb_agg(to_jsonb(t) ORDER BY run_id,test_key) FROM public.ff47_test_run_cases t),'audit',(SELECT jsonb_agg(to_jsonb(t) ORDER BY id) FROM public.ff47_test_audit t))")
def denied(q):
    sql(auth+"DO $$ BEGIN PERFORM "+q+"; RAISE EXCEPTION 'unexpected allow'; EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;")
def blocked(lock,call):
    restore()
    before=snapshot()
    # Keep the blocker connection open; synchronization is through actual lock wait.
    holder=subprocess.Popen(cmd,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,bufsize=1)
    worker=None
    try:
        holder.stdin.write("BEGIN; "+lock+"; SELECT 'locked';\n");holder.stdin.flush()
        assert holder.stdout.readline().strip()=="locked"
        worker=subprocess.Popen(cmd,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
        worker.stdin.write(auth+"SET application_name='ff47-write-qa'; SELECT "+call+";\n");worker.stdin.close();worker.stdin=None
        for _ in range(100):
            if sql("SELECT count(*) FROM pg_stat_activity WHERE application_name='ff47-write-qa' AND wait_event_type='Lock'")=="1":break
            if worker.poll() is not None:raise AssertionError("worker did not wait for lock")
            time.sleep(.05)
        else:raise AssertionError("lock not observed")
        sql(f"DELETE FROM auth.sessions WHERE id='{S}'")
        holder.stdin.write("COMMIT;\n");holder.stdin.flush();holder.stdin.close();holder.stdin=None
        holder.communicate(timeout=10)
        out,err=worker.communicate(timeout=10)
        assert worker.returncode!=0 and 'صلاحية المدير العام' in err,(out,err)
        assert snapshot()==before,"revoked request changed persisted results"
    finally:
        for p in (worker,holder):
            if p and p.poll() is None:p.kill();p.wait()
try:
    run("docker","run","-d","--name",PG,"-e","POSTGRES_PASSWORD=local-ff47-qa-only","mirror.gcr.io/library/postgres:16.11")
    for _ in range(60):
        try:run("docker","exec",PG,"pg_isready","-h","127.0.0.1","-U","postgres");break
        except subprocess.CalledProcessError:time.sleep(1)
    else:raise RuntimeError("disposable database unavailable")
    sql("""
CREATE SCHEMA auth;
CREATE SCHEMA ff_private;
CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$SELECT coalesce(nullif(current_setting('request.jwt.claims',true),'')::jsonb,'{}'::jsonb)$$;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$SELECT (auth.jwt()->>'sub')::uuid$$;
CREATE TABLE auth.users(id uuid PRIMARY KEY,deleted_at timestamptz,banned_until timestamptz);
CREATE TABLE auth.sessions(id uuid PRIMARY KEY,user_id uuid,created_at timestamptz,not_after timestamptz);
CREATE TABLE ff_private.step12_staff_session_cutoffs(user_id uuid PRIMARY KEY,not_before timestamptz);
CREATE TABLE public.ff_profiles(user_id uuid PRIMARY KEY,role text,active boolean);
CREATE TABLE public.ff47_test_catalog(test_key text PRIMARY KEY,sort_order int,category_name text,title text,expected text,priority text,active boolean);
CREATE TABLE public.ff47_test_runs(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),release_version text,title text,state text DEFAULT 'draft',created_by uuid,created_at timestamptz DEFAULT now(),updated_at timestamptz,completed_at timestamptz);
CREATE TABLE public.ff47_test_run_cases(run_id uuid,test_key text,sort_order int,category_name text,title text,expected text,priority text,state text DEFAULT 'not_tested',notes text DEFAULT '',tested_by uuid,tested_at timestamptz,PRIMARY KEY(run_id,test_key));
CREATE TABLE public.ff47_test_audit(id bigint GENERATED ALWAYS AS IDENTITY,run_id uuid,action text,actor_id uuid,test_key text,old_state text,new_state text,old_notes text,new_notes text,changed_at timestamptz DEFAULT now());
""")
    for f in fixture['functions']:
        sql(f['definition']+';')
        actual=sql("SELECT md5(pg_get_functiondef(oid)) FROM pg_proc WHERE pronamespace='public'::regnamespace AND proname='"+f['proname']+"'")
        assert actual==f['digest'],(f['proname'],actual,f['digest'])
    sql("""
REVOKE ALL ON FUNCTION public.ff47_test_case_save(uuid,text,text,text),public.ff47_test_run_create(text,text),public.ff47_test_run_set_state(uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.ff47_test_case_save(uuid,text,text,text),public.ff47_test_run_create(text,text),public.ff47_test_run_set_state(uuid,text) TO authenticated,service_role;
""")
    sql(migration)
    assert sql("SELECT count(*) FROM pg_proc WHERE pronamespace='public'::regnamespace AND proname IN ('ff47_test_case_save','ff47_test_run_create','ff47_test_run_set_state') AND NOT has_function_privilege('anon',oid,'EXECUTE') AND has_function_privilege('authenticated',oid,'EXECUTE')")=="3"
    sql(f"""INSERT INTO auth.users(id) VALUES('{M}'); INSERT INTO public.ff_profiles VALUES('{M}','manager',true);
INSERT INTO public.ff47_test_catalog VALUES('a',1,'group','A','expected A','critical',true);
INSERT INTO public.ff47_test_runs(id,release_version,title,state) VALUES('{R}','QA','QA','in_progress');
INSERT INTO public.ff47_test_run_cases(run_id,test_key,sort_order,category_name,title,expected,priority,state) VALUES('{R}','a',1,'group','A','expected A','critical','passed');""")
    restore()
    save=f"public.ff47_test_case_save('{R}','a','failed','QA note')"
    same=f"public.ff47_test_case_save('{R}','a','passed','')"
    state=f"public.ff47_test_run_set_state('{R}','completed')"
    same_state=f"public.ff47_test_run_set_state('{R}','in_progress')"
    create="public.ff47_test_run_create('QA','new QA')"
    rowlock=f"SELECT id FROM public.ff47_test_runs WHERE id='{R}' FOR UPDATE"
    # SELECT would print a UUID before the synchronization marker; use DO instead.
    rowlock=f"DO $$ BEGIN PERFORM id FROM public.ff47_test_runs WHERE id='{R}' FOR UPDATE; END $$"
    caselock=f"DO $$ BEGIN PERFORM test_key FROM public.ff47_test_run_cases WHERE run_id='{R}' FOR UPDATE; END $$"
    for lock,call in [(rowlock,save),(caselock,same),(rowlock,state),(rowlock,same_state),("LOCK TABLE public.ff47_test_catalog IN ACCESS EXCLUSIVE MODE",create)]:
        blocked(lock,call)
    restore()
    # Simulate revocation in the same transaction after audit insert. Final check
    # must roll back the result and audit; deletion of session is also rolled back.
    sql(f"""CREATE FUNCTION public.qa_revoke() RETURNS trigger LANGUAGE plpgsql AS $$BEGIN DELETE FROM auth.sessions WHERE id='{S}'; RETURN NEW; END $$;
CREATE TRIGGER qa_revoke AFTER INSERT ON public.ff47_test_audit FOR EACH ROW EXECUTE FUNCTION public.qa_revoke();""")
    before=snapshot()
    for call in (save,state,create):
        denied(call);assert snapshot()==before;assert sql(f"SELECT count(*) FROM auth.sessions WHERE id='{S}'")=="1"
    sql("DROP TRIGGER qa_revoke ON public.ff47_test_audit")
    assert json.loads(sql(auth+f"SELECT {same}"))['unchanged'] is True
    assert json.loads(sql(auth+f"SELECT {state}"))['saved'] is True
    assert json.loads(sql(auth+f"SELECT {create}"))['cases_count']==1
    assert sql("SELECT count(*) FROM public.ff47_test_audit")=="2"
    print("PASS FF47: five concurrent revocation paths, three post-audit rollback paths, idempotent and authorized success, unchanged ACL; isolated fixture only",flush=True)
finally:
    subprocess.run(["docker","rm","-f",PG],check=False,stdout=subprocess.DEVNULL)
