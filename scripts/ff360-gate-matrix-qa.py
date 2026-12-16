"""F7/F8 gate matrix on disposable Postgres only. No production endpoint or credentials."""
from itertools import product
from pathlib import Path
import json
import re
import subprocess
import time

ROOT=Path(__file__).resolve().parents[1]
PG="ff360-gate-matrix-qa"
MANAGER="10000000-0000-4000-8000-000000000001"
WORKER="10000000-0000-4000-8000-000000000002"
BRANCH="10000000-0000-4000-8000-000000000003"
SESSION="10000000-0000-4000-8000-000000000004"
OTHER="10000000-0000-4000-8000-000000000005"
WORKER_SESSION="10000000-0000-4000-8000-000000000006"

def run(*args,input=None):
    return subprocess.run(args,input=input,text=True,check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE).stdout.strip()
def sql(q):
    return run("docker","exec","-i",PG,"psql","-U","postgres","-d","postgres","-Atq","-v","ON_ERROR_STOP=1",input=q)
def definition(path,name,tag="function"):
    source=(ROOT/"supabase"/path).read_text()
    pat=r"CREATE (?:OR REPLACE )?FUNCTION ff_private\."+name+r"\([\s\S]*?\$"+tag+r"\$\s*;"
    matches=re.findall(pat,source)
    assert len(matches)==1,(path,name,len(matches))
    return matches[0]

# The existing two unchanged routines are pinned to their verified database digests.
# Other guard definitions are extracted from the exact committed migration sources.
PINNED = "CREATE OR REPLACE FUNCTION ff_private.ff360_gl_dev_guard(p_branch uuid)\n RETURNS void\n LANGUAGE plpgsql\n SET search_path TO ''\nAS $function$\nBEGIN\n PERFORM ff_private.ff360_financial_dev_guard(p_branch);\n IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate g WHERE g.singleton AND g.enabled AND g.acceptance_ref IS NOT NULL) THEN RAISE EXCEPTION 'accounting development gate disabled' USING ERRCODE='55000';END IF;\nEND $function$\n;\nCREATE OR REPLACE FUNCTION ff_private.ff360_manager_context(p_branch uuid)\n RETURNS boolean\n LANGUAGE sql\n STABLE\n SET search_path TO ''\nAS $function$\n select coalesce(auth.uid() is not null and public.ff_step12_session_valid() and public.ff_is_manager() and (p_branch is null or ff_private.ff360_is_operating_branch(p_branch)),false)\n$function$\n;"
defs=[definition("ff360-f7-f8-manager-preview-session-recheck.sql","ff360_master_editor_authorized"),
      definition("ff360-f7-pos-draft-session-recheck.sql","ff360_pos_draft_scope_current","scope"),
      definition("ff360-f7-financial-session-recheck.sql","ff360_financial_dev_guard"),
      definition("ff360-f8-session-recheck.sql","ff360_inventory_session_guard","scope"),
      definition("ff360-f8-session-recheck.sql","ff360_purchase_dev_guard")]
gates=("financial","gl","inventory")
checks=0
def claims(actor=MANAGER,session=SESSION):
    return "SET request.jwt.claims='"+json.dumps({"sub":actor,"session_id":session,"role":"authenticated"})+"'; "
def check(fn,branch,expected,claim=None):
    global checks
    arg="NULL" if branch is None else "'"+branch+"'::uuid"
    q=(claims() if claim is None else claim)+"DO $qa$ DECLARE state text:='00000'; BEGIN BEGIN PERFORM ff_private."+fn+"("+arg+"); EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE; END; IF state<>'"+expected+"' THEN RAISE EXCEPTION 'gate outcome mismatch: "+fn+" expected "+expected+" got %',state;END IF;END $qa$;"
    sql(q)
    checks+=1
try:
    run("docker","run","-d","--name",PG,"-e","POSTGRES_PASSWORD=local-gate-qa-only","mirror.gcr.io/library/postgres:16.11")
    for i in range(60):
        try:
            run("docker","exec",PG,"pg_isready","-h","127.0.0.1","-U","postgres")
            break
        except subprocess.CalledProcessError:
            time.sleep(1)
    else:
        raise RuntimeError("disposable database unavailable")
    sql("""
CREATE SCHEMA auth;
CREATE SCHEMA ff_private;
CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $qa$SELECT coalesce(nullif(current_setting('request.jwt.claims',true),'')::jsonb,'{}'::jsonb)$qa$;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $qa$SELECT (auth.jwt()->>'sub')::uuid$qa$;
CREATE TABLE public.ff_profiles(user_id uuid PRIMARY KEY,active boolean,role text);
CREATE TABLE auth.users(id uuid PRIMARY KEY,deleted_at timestamptz,banned_until timestamptz);
CREATE TABLE auth.sessions(id uuid PRIMARY KEY,user_id uuid,created_at timestamptz,not_after timestamptz);
CREATE TABLE ff_private.step12_staff_session_cutoffs(user_id uuid PRIMARY KEY,not_before timestamptz);
CREATE TABLE public.ff_branches(id uuid PRIMARY KEY,active boolean);
CREATE FUNCTION ff_private.ff360_is_operating_branch(b uuid) RETURNS boolean LANGUAGE sql STABLE AS $qa$SELECT EXISTS(SELECT FROM public.ff_branches WHERE id=b AND active)$qa$;
-- Stub the pre-existing session/role helper only; actual strict authorization and gate bodies are tested.
CREATE FUNCTION public.ff_step12_session_valid() RETURNS boolean LANGUAGE sql STABLE AS $qa$SELECT auth.uid() IS NOT NULL$qa$;
CREATE FUNCTION public.ff_is_manager() RETURNS boolean LANGUAGE sql STABLE AS $qa$SELECT EXISTS(SELECT FROM public.ff_profiles WHERE user_id=auth.uid() AND active AND role='manager')$qa$;
""" + f"""
INSERT INTO public.ff_profiles VALUES('{MANAGER}',true,'manager'),('{WORKER}',true,'cashier');
INSERT INTO auth.users(id) VALUES('{MANAGER}'),('{WORKER}');
INSERT INTO auth.sessions VALUES('{SESSION}','{MANAGER}',clock_timestamp()-interval '1 hour',clock_timestamp()+interval '1 hour'),('{WORKER_SESSION}','{WORKER}',clock_timestamp()-interval '1 hour',clock_timestamp()+interval '1 hour');
INSERT INTO public.ff_branches VALUES('{BRANCH}',true);
""" + "\n".join("CREATE TABLE ff_private.ff360_"+g+"_dev_gate(singleton boolean PRIMARY KEY,enabled boolean NOT NULL,acceptance_ref text); INSERT INTO ff_private.ff360_"+g+"_dev_gate VALUES(true,false,NULL);" for g in gates)
      + "\n".join([defs[0],PINNED,defs[1],defs[2],defs[3],defs[4]]))
    assert sql("SELECT md5(pg_get_functiondef('ff_private.ff360_gl_dev_guard(uuid)'::regprocedure))")=="fa1085690b6cfb248ac06c84251a2980"
    assert sql("SELECT md5(pg_get_functiondef('ff_private.ff360_manager_context(uuid)'::regprocedure))")=="441ef8fc5e10efcfb9d6eb44ffdff820"
    functions=("ff360_financial_dev_guard","ff360_gl_dev_guard","ff360_inventory_session_guard","ff360_purchase_dev_guard")
    # All 8 gate combinations: GL requires financial AND GL; inventory and purchase
    # require inventory independently. A closed gate yields 55000, not success.
    for f,g,i in product((False,True),repeat=3):
        sql("".join("UPDATE ff_private.ff360_"+name+"_dev_gate SET enabled="+str(value).lower()+",acceptance_ref='QA-only';" for name,value in zip(gates,(f,g,i))))
        for fn,allowed in zip(functions,(f,f and g,i,i)):
            check(fn,BRANCH,"00000" if allowed else "55000")
    print("PASS F7/F8 all eight gate combinations (32 checks)",flush=True)
    # Enabled alone is insufficient: every gate must carry its acceptance reference.
    for missing in gates:
        sql("".join("UPDATE ff_private.ff360_"+name+"_dev_gate SET enabled=true,acceptance_ref="+("NULL" if name==missing else "'QA-only'")+";" for name in gates))
        for fn,allowed in zip(functions,(missing!="financial",missing not in ("financial","gl"),missing!="inventory",missing!="inventory")):
            check(fn,BRANCH,"00000" if allowed else "55000")
    print("PASS F7/F8 missing acceptance references (12 checks)",flush=True)
    sql("".join("UPDATE ff_private.ff360_"+name+"_dev_gate SET enabled=true,acceptance_ref='QA-only';" for name in gates))
    for fn in functions:
        check(fn,OTHER,"42501")
        check(fn,BRANCH,"42501",claims(WORKER,WORKER_SESSION))
        check(fn,BRANCH,"42501",claims(MANAGER,OTHER))
        check(fn,BRANCH,"42501",claims(MANAGER,"bad"))
        check(fn,BRANCH,"42501","SET request.jwt.claims='{}'; ")
        check(fn,None,"00000" if fn in functions[2:] else "42501")
    sql(f"UPDATE auth.sessions SET not_after=clock_timestamp()-interval '1 second' WHERE id='{SESSION}'")
    for fn in functions: check(fn,BRANCH,"42501")
    sql(f"UPDATE auth.sessions SET not_after=clock_timestamp()+interval '1 hour' WHERE id='{SESSION}'; INSERT INTO ff_private.step12_staff_session_cutoffs VALUES('{MANAGER}',clock_timestamp())")
    for fn in functions: check(fn,BRANCH,"42501")
    sql(f"DELETE FROM ff_private.step12_staff_session_cutoffs WHERE user_id='{MANAGER}'")
    for fn in functions: check(fn,BRANCH,"00000")
    assert checks==80,checks
    print("PASS F7/F8 80 isolated gate/scope/session checks; no live gates or posting touched",flush=True)
    # Isolate identity/session lifecycle transitions from gate state: all gates remain
    # enabled only inside the disposable database. Every transition is restored.
    def all_guards(expected,claim=None):
        for fn in functions: check(fn,BRANCH,expected,claim)
    all_guards("42501",claims(MANAGER,WORKER_SESSION))
    all_guards("42501","SET request.jwt.claims='"+json.dumps({"sub":MANAGER,"role":"authenticated"})+"'; ")
    transitions=(
        (f"UPDATE public.ff_profiles SET active=false WHERE user_id='{MANAGER}'",f"UPDATE public.ff_profiles SET active=true WHERE user_id='{MANAGER}'"),
        (f"UPDATE public.ff_profiles SET role='cashier' WHERE user_id='{MANAGER}'",f"UPDATE public.ff_profiles SET role='manager' WHERE user_id='{MANAGER}'"),
        (f"UPDATE auth.users SET deleted_at=clock_timestamp() WHERE id='{MANAGER}'",f"UPDATE auth.users SET deleted_at=NULL WHERE id='{MANAGER}'"),
        (f"UPDATE auth.users SET banned_until=clock_timestamp()+interval '1 hour' WHERE id='{MANAGER}'",f"UPDATE auth.users SET banned_until=clock_timestamp()-interval '1 hour' WHERE id='{MANAGER}'"),
        (f"UPDATE public.ff_branches SET active=false WHERE id='{BRANCH}'",f"UPDATE public.ff_branches SET active=true WHERE id='{BRANCH}'"),
        (f"DELETE FROM auth.sessions WHERE id='{SESSION}'",f"INSERT INTO auth.sessions VALUES('{SESSION}','{MANAGER}',clock_timestamp()-interval '1 hour',clock_timestamp()+interval '1 hour')"),
    )
    for deny,restore in transitions:
        sql(deny)
        all_guards("42501")
        sql(restore)
        all_guards("00000")
    sql(f"UPDATE auth.sessions SET not_after=NULL WHERE id='{SESSION}'")
    all_guards("00000")
    sql(f"UPDATE auth.sessions SET not_after=clock_timestamp()+interval '1 hour' WHERE id='{SESSION}'")
    all_guards("00000")
    assert checks==144,checks
    print("PASS F7/F8 64 additional isolated identity/session lifecycle checks; 144 total; no live gates or posting touched",flush=True)
except Exception:
    subprocess.run(["docker","logs",PG],check=False)
    raise
finally:
    subprocess.run(["docker","rm","-f",PG],check=False,stdout=subprocess.DEVNULL)
