"""A09 HTTP contract test. Disposable PostgreSQL/PostgREST only; no live credentials."""
from concurrent.futures import ThreadPoolExecutor
import base64
import hashlib
import hmac
import json
import os
import subprocess
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SECRET = "local-a09-test-only-not-production-jwt-secret-123456789"
MANAGER = "10000000-0000-4000-8000-000000000001"
WORKER = "10000000-0000-4000-8000-000000000002"
BRANCH = "10000000-0000-4000-8000-000000000003"
URL = "http://127.0.0.1:18090"
PG = "a09-pg"
REST = "a09-rest"
NETWORK = "a09-http-qa"


def run(*args, input=None):
    return subprocess.run(args, input=input, text=True, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout


def sql(query):
    return run("docker", "exec", "-i", PG, "psql", "-U", "postgres", "-d", "postgres", "-At", "-v", "ON_ERROR_STOP=1", input=query).strip()


def token(uid):
    def enc(value):
        return base64.urlsafe_b64encode(value).rstrip(b"=").decode()
    unsigned = enc(b'{"alg":"HS256","typ":"JWT"}') + "." + enc(json.dumps({"role":"authenticated","sub":uid,"exp":int(time.time())+600}, separators=(",",":")).encode())
    return unsigned + "." + enc(hmac.new(SECRET.encode(),unsigned.encode(),hashlib.sha256).digest())


def call(name, args, uid=WORKER):
    req = urllib.request.Request(URL + "/rpc/" + name, json.dumps(args).encode(), {"Content-Type":"application/json","Authorization":"Bearer "+token(uid)}, method="POST")
    try:
        with urllib.request.urlopen(req,timeout=15) as res:
            return res.status, res.read().decode()
    except urllib.error.HTTPError as err:
        return err.code, err.read().decode()


def wait_for(fn, description):
    for _ in range(60):
        try:
            if fn():
                return
        except (OSError, subprocess.CalledProcessError):
            pass
        time.sleep(1)
    raise RuntimeError("Not ready: " + description)


fixture = f"""
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE authenticator LOGIN PASSWORD 'test-only-a09' NOINHERIT;
GRANT anon, authenticated TO authenticator;
CREATE SCHEMA auth;
CREATE SCHEMA ff_private;
GRANT USAGE ON SCHEMA public, auth TO anon,authenticated;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
 SELECT (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid
$$;
CREATE TABLE public.ff_profiles(user_id uuid PRIMARY KEY,role text,active boolean);
INSERT INTO public.ff_profiles VALUES('{MANAGER}','manager',true),('{WORKER}','cashier',true);
CREATE TABLE public.ff82_content_grants(id bigint PRIMARY KEY,recipient uuid,starts_at timestamptz,ends_at timestamptz,revoked_at timestamptz);
INSERT INTO public.ff82_content_grants VALUES(10,'{WORKER}',now()-interval '1 hour',now()+interval '1 hour',now());
CREATE TABLE public.ff_ui_versions(id bigint PRIMARY KEY,screen_scope text,role_scope text,branch_id uuid,device text,previous_id bigint,published_at timestamptz,published_by uuid);
INSERT INTO public.ff_ui_versions VALUES(20,'cashier','cashier','{BRANCH}','mobile',NULL,NULL,NULL);
CREATE TABLE public.ff_content_versions(id bigint PRIMARY KEY,content_key text,role_scope text,branch_id uuid,previous_id bigint,published_at timestamptz,published_by uuid);
INSERT INTO public.ff_content_versions VALUES(30,'cashier.title','cashier','{BRANCH}',NULL,NULL,NULL);
CREATE TABLE public.ff_ui_trials(id bigint PRIMARY KEY);
CREATE TABLE public.ff82_content_audit(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,actor_id uuid,grant_id bigint REFERENCES public.ff82_content_grants(id),action text,outcome text,reason text,design_revision bigint,revision_id bigint);
ALTER TABLE public.ff82_content_audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ff82_content_audit FROM PUBLIC,anon,authenticated;
"""
migration = (ROOT/"supabase/migrations/20261125_a09_manager_denial_audit.sql").read_text()
endpoints = [
    ("ff_ui_publish", {"p_id":20}, "design_publish",20),
    ("ff_ui_rollback", {"p_current":20}, "design_restore",20),
    ("ff_ui_control_trial", {"p_id":20,"p_accounts":[WORKER],"p_hours":1}, "design_trial",20),
    ("ff_content_publish", {"p_id":30}, "content_publish",30),
    ("ff_content_create_draft", {"p_key":"cashier.title","p_role":"cashier","p_branch":BRANCH,"p_body":None}, "content_restore",None),
    ("ff_ui_save_draft", {"p_role":"cashier","p_branch":BRANCH,"p_device":"mobile","p_pack":"D01","p_text":"","p_bar":"labels","p_restore":20}, "design_restore_draft",20),
    ("ff_ui_named_draft", {"p_role":"cashier","p_branch":BRANCH,"p_device":"mobile","p_pack":"D01","p_text":"","p_bar":"labels","p_name":"test","p_description":""}, "design_manager_draft",None),
    ("ff_a07_named_design", {"p_screen":"cashier","p_role":"cashier","p_branch":BRANCH,"p_device":"mobile","p_pack":"D01","p_text":"","p_bar":"labels","p_name":"test","p_description":"","p_cards":None,"p_style":{}}, "design_manager_draft",None),
    ("ff81_named_card_draft", {"p_role":"cashier","p_branch":BRANCH,"p_device":"mobile","p_pack":"D01","p_text":"","p_bar":"labels","p_name":"test","p_description":"","p_cards":None}, "design_card_draft",None),
    ("ff82_set_grant", {"p_recipient":WORKER,"p_branch":BRANCH,"p_screen":"cashier","p_capabilities":["edit"],"p_start":"2026-11-25T00:00:00Z","p_end":"2026-11-26T00:00:00Z"}, "grant_manage",None),
    ("ff_a09_set_grant", {"p_recipient":WORKER,"p_branch":BRANCH,"p_screen":"cashier","p_capabilities":["edit"],"p_start":"2026-11-25T00:00:00Z","p_end":"2026-11-26T00:00:00Z","p_kinds":["text"]}, "grant_manage",None),
    ("ff82_revoke_grant", {"p_id":10}, "grant_revoke",10),
]
try:
    run("docker","network","create",NETWORK)
    run("docker","run","-d","--name",PG,"--network",NETWORK,"-e","POSTGRES_PASSWORD=test-only-a09","mirror.gcr.io/library/postgres:16.11")
    wait_for(lambda: run("docker","exec",PG,"pg_isready","-h","127.0.0.1","-U","postgres"),"PostgreSQL")
    sql(fixture + migration + """
DO $$DECLARE f record; BEGIN
 FOR f IN SELECT p.oid::regprocedure AS fn FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname IN ('ff_ui_publish','ff_ui_rollback','ff_ui_control_trial','ff_content_publish','ff_content_create_draft','ff_ui_save_draft','ff_ui_named_draft','ff_a07_named_design','ff81_named_card_draft','ff82_set_grant','ff_a09_set_grant','ff82_revoke_grant')
 LOOP EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC,anon',f.fn); EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated',f.fn); END LOOP;
END $$;
""")
    run("docker","run","-d","--name",REST,"--network",NETWORK,"-p","127.0.0.1:18090:3000","-e","PGRST_DB_URI=postgres://authenticator:test-only-a09@a09-pg:5432/postgres","-e","PGRST_DB_SCHEMAS=public","-e","PGRST_DB_ANON_ROLE=anon","-e","PGRST_JWT_SECRET="+SECRET,"mirror.gcr.io/postgrest/postgrest:v12.2.12")
    wait_for(lambda: urllib.request.urlopen(URL+"/",timeout=2).status==200,"PostgREST")
    for name,args,action,target in endpoints:
        before=int(sql("SELECT count(*) FROM ff82_content_audit;"))
        status,body=call(name,args)
        assert status==403,(name,status,body)
        row=json.loads(sql("SELECT row_to_json(a)::text FROM ff82_content_audit a ORDER BY id DESC LIMIT 1;"))
        assert int(sql("SELECT count(*) FROM ff82_content_audit;"))==before+1,(name,"missing committed audit")
        assert row["actor_id"]==WORKER and row["grant_id"]==10 and row["action"]==action and row["attempted_revision"]==target and row["reason"]=="manager_only:revoked" and row["effect"]=="no_change" and row["outcome"]=="denied",row
        print("PASS HTTP 403 + committed audit:",name,flush=True)
    assert sql("SELECT count(*) FROM ff_ui_versions WHERE published_at IS NOT NULL;")=="0"
    assert sql("SELECT count(*) FROM ff_content_versions WHERE published_at IS NOT NULL;")=="0"
    assert sql("SELECT count(*) FROM ff_ui_trials;")=="0"
    assert sql("SELECT count(*) FROM ff82_content_grants WHERE revoked_at IS NOT NULL;")=="1"
    for name,args in [("ff_ui_publish",{"p_id":20}),("ff_content_publish",{"p_id":30})]:
        status,body=call(name,args,MANAGER)
        assert status in (200,204),(name,status,body)
    assert sql("SELECT count(*) FROM ff_ui_versions WHERE published_at IS NOT NULL;")=="1"
    assert sql("SELECT count(*) FROM ff_content_versions WHERE published_at IS NOT NULL;")=="1"
    print("PASS manager publish unchanged; all 12 real HTTP denials committed without side effects",flush=True)

    # STEP07: exercise the actual scoped migration and grant-window function with
    # two independent database sessions. The fixture supplies only the tables
    # needed by the denial path; the positive design/data contracts run against
    # the actual Supabase database in step07_delegation_rollback.sql.
    sql("""
ALTER TABLE public.ff82_content_grants ADD COLUMN role_scope text,
 ADD COLUMN branch_id uuid, ADD COLUMN screen text,
 ADD COLUMN capabilities text[], ADD COLUMN edit_kinds text[],
 ADD COLUMN revoked_by uuid, ADD COLUMN granted_by uuid;
ALTER TABLE public.ff82_content_grants ADD CONSTRAINT ff82_content_grants_edit_kinds_check
 CHECK (edit_kinds <@ ARRAY['text','colors','buttons','layout']::text[]);
ALTER TABLE public.ff_ui_versions ADD COLUMN actor_id uuid,
 ADD COLUMN style_config jsonb, ADD COLUMN card_layout jsonb,
 ADD COLUMN pack text, ADD COLUMN bar text, ADD COLUMN layout_text text,
 ADD COLUMN draft_name text, ADD COLUMN draft_description text;
ALTER TABLE public.ff82_content_audit ADD COLUMN content_key text;
CREATE TABLE public.ff_branches(id uuid PRIMARY KEY,active boolean);
CREATE TABLE public.ff_user_branches(user_id uuid,branch_id uuid);
""" + f"""
INSERT INTO public.ff_branches VALUES('{BRANCH}',true);
INSERT INTO public.ff_user_branches VALUES('{WORKER}','{BRANCH}');
UPDATE public.ff82_content_grants SET role_scope='cashier',branch_id='{BRANCH}',
 screen='cashier',capabilities=ARRAY['view','edit'],edit_kinds=ARRAY['layout'],
 starts_at=clock_timestamp()-interval '1 minute',ends_at=clock_timestamp()+interval '10 minutes',revoked_at=NULL WHERE id=10;
""" + (ROOT/"supabase/ff87-delegation-window.sql").read_text()
    + (ROOT/"supabase/migrations/20261125_step07_delegation_scope.sql").read_text()
    + """
UPDATE public.ff82_content_grants SET edit_kinds=ARRAY['fonts'] WHERE id=10;
REVOKE ALL ON FUNCTION public.ff82_my_grant(),public.ff_a09_design_draft(text,jsonb,text,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.ff82_my_grant(),public.ff_a09_design_draft(text,jsonb,text,bigint) TO authenticated;
NOTIFY pgrst,'reload schema';
""")
    def active_grant():
        status,body=call("ff82_my_grant",{})
        return status==200 and len(json.loads(body))==1
    wait_for(active_grant,"STEP07 active grant and schema cache")
    args={"p_device":"mobile","p_patch":{"font":"tahoma"},"p_name":"QA race","p_base":None}
    def blocked_worker(manager_statement, expiry=False):
        # The manager holds a write lock until the worker's actual HTTP call is
        # observed waiting for its SHARE lock. Commit only after that observation.
        holder=subprocess.Popen(
            ["docker","exec","-i",PG,"psql","-U","postgres","-d","postgres","-At","-v","ON_ERROR_STOP=1"],
            stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
        try:
            claims=json.dumps({"sub":MANAGER})
            holder.stdin.write("SET application_name='step07-holder'; BEGIN; "
                + "SELECT set_config('request.jwt.claims','"+claims+"',true); "
                + manager_statement+";\n")
            holder.stdin.flush()
            wait_for(lambda: sql("""SELECT count(*) FROM pg_locks l JOIN pg_stat_activity a USING(pid)
                WHERE a.application_name='step07-holder' AND l.relation='public.ff82_content_grants'::regclass
                AND l.mode='RowExclusiveLock' AND l.granted AND a.state='idle in transaction'""")=="1","manager write lock")
            with ThreadPoolExecutor(max_workers=1) as pool:
                future=pool.submit(call,"ff_a09_design_draft",args)
                try:
                    wait_for(lambda: sql("""SELECT count(*) FROM pg_locks
                        WHERE relation='public.ff82_content_grants'::regclass AND mode='ShareLock' AND NOT granted""")=="1","worker waiting for grant lock")
                    if expiry:
                        # Wall-clock expiry occurs while the worker is blocked.
                        time.sleep(3)
                finally:
                    holder.stdin.write("COMMIT;\n\\q\n")
                    holder.stdin.flush()
                status,body=future.result(timeout=15)
            assert holder.wait(timeout=10)==0,holder.stderr.read()
            assert status==200 and json.loads(body).get("ok") is False,(status,body)
            assert sql("SELECT count(*) FROM ff_ui_versions WHERE draft_name='QA race'")=="0"
            audit=json.loads(sql("SELECT row_to_json(a) FROM ff82_content_audit a ORDER BY id DESC LIMIT 1"))
            assert audit["actor_id"]==WORKER and audit["action"]=="design_draft" and audit["outcome"]=="denied" and audit["effect"]=="no_change",audit
        finally:
            if holder.poll() is None:
                holder.kill()
                holder.wait(timeout=10)
    blocked_worker("SELECT public.ff82_revoke_grant(10)")
    assert not active_grant()
    print("PASS STEP07 real concurrent revoke vs HTTP edit: edit blocked, rechecked, denied, no write",flush=True)
    sql("UPDATE public.ff82_content_grants SET revoked_at=NULL,revoked_by=NULL,ends_at=clock_timestamp()+interval '10 minutes' WHERE id=10")
    assert active_grant()
    blocked_worker("UPDATE public.ff82_content_grants SET ends_at=clock_timestamp()+interval '2 seconds' WHERE id=10",expiry=True)
    assert not active_grant()
    print("PASS STEP07 real concurrent expiry during lock wait: edit rechecked, denied, audit persisted",flush=True)

    # STEP08 uses real release RPCs and locks, with minimal non-lifecycle validation
    # fixtures. Full validators/positive restoration run in the live rollback suite.
    sql("""
CREATE TABLE auth.users(id uuid PRIMARY KEY);
INSERT INTO auth.users SELECT user_id FROM public.ff_profiles;
ALTER TABLE public.ff_profiles ADD COLUMN display_name text DEFAULT 'QA account';
ALTER TABLE public.ff_ui_versions ADD COLUMN restored_from bigint;
ALTER TABLE public.ff_ui_trials ADD COLUMN version_id bigint,
 ADD COLUMN recipient uuid, ADD COLUMN started_by uuid,
 ADD COLUMN started_at timestamptz DEFAULT clock_timestamp(), ADD COLUMN ends_at timestamptz,
 ADD COLUMN stopped_at timestamptz, ADD COLUMN stopped_by uuid;
ALTER TABLE public.ff_ui_trials ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY;
ALTER TABLE public.ff_content_versions ADD COLUMN body text, ADD COLUMN actor_id uuid;
CREATE TABLE public.ff_content_catalog(key text PRIMARY KEY,screen text);
INSERT INTO public.ff_content_catalog VALUES('cashier.title','cashier');
CREATE TABLE public.ff_audit_log(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,actor_id uuid,action text,entity_type text,entity_id text,branch_id uuid,details jsonb);
ALTER TABLE public.ff_audit_log ENABLE ROW LEVEL SECURITY;
CREATE TABLE ff_private.a07_design_packs(code text PRIMARY KEY);
INSERT INTO ff_private.a07_design_packs VALUES('D01'),('D02'),('D03');
CREATE FUNCTION ff_private.a07_valid_style(v jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$SELECT jsonb_typeof(v)='object'$$;
CREATE FUNCTION ff_private.a07_valid_elements(v jsonb,s text) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$SELECT true$$;
CREATE FUNCTION public.ff81_validate_cards(v jsonb) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$SELECT v IS NULL OR jsonb_typeof(v)='array'$$;
CREATE FUNCTION public.ff83_valid_content(k text,v text) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$SELECT v IS NULL OR length(v)>0$$;
CREATE FUNCTION public.ff_has_branch(b uuid) RETURNS boolean LANGUAGE sql STABLE AS $$SELECT EXISTS(SELECT FROM public.ff_user_branches WHERE user_id=auth.uid() AND branch_id=b)$$;
""" + f"""
UPDATE public.ff_ui_versions SET style_config='{{}}',pack='D01',bar='labels' WHERE id=20;
INSERT INTO public.ff_ui_versions(id,screen_scope,role_scope,branch_id,device,previous_id,pack,bar,style_config)
 VALUES(40,'cashier','cashier','{BRANCH}','mobile',20,'D02','labels','{{}}'),(41,'cashier','cashier','{BRANCH}','mobile',20,'D03','icons','{{}}');
UPDATE public.ff_content_versions SET body='old',actor_id='{MANAGER}' WHERE id=30;
INSERT INTO public.ff_content_versions(id,content_key,role_scope,branch_id,previous_id,body,actor_id)
 VALUES(50,'cashier.title','cashier','{BRANCH}',30,'winner','{MANAGER}'),(51,'cashier.title','cashier','{BRANCH}',30,'loser','{MANAGER}');
""" + (ROOT/"supabase/migrations/20261125_step08_release_lifecycle.sql").read_text()
    + """
CREATE TRIGGER qa_design_audit AFTER UPDATE OF published_at ON public.ff_ui_versions FOR EACH ROW EXECUTE FUNCTION ff_private.a07_design_audit();
NOTIFY pgrst,'reload schema';
""")
    def release_ready():
        status,body=call("ff_step08_release_impact",{"p_kind":"design","p_id":40},MANAGER)
        return status==200 and json.loads(body).get("valid") is True
    wait_for(release_ready,"STEP08 release RPC schema")
    for name,args in [("ff_step08_content_trial",{"p_id":51,"p_accounts":[WORKER],"p_hours":1}),("ff_step08_content_restore",{"p_current":30})]:
        before=int(sql("SELECT count(*) FROM ff82_content_audit"))
        status,body=call(name,args)
        assert status==403,(name,status,body)
        assert int(sql("SELECT count(*) FROM ff82_content_audit"))==before+1,(name,"no denial audit")
        audit=json.loads(sql("SELECT row_to_json(a) FROM ff82_content_audit a ORDER BY id DESC LIMIT 1"))
        assert audit["actor_id"]==WORKER and audit["outcome"]=="denied" and audit["effect"]=="no_change",audit
    status,body=call("ff_step08_release_impact",{"p_kind":"design","p_id":40})
    assert status==403,(status,body)
    print("PASS STEP08 new manager-only endpoints reject non-manager HTTP; write denials audited",flush=True)
    holder=subprocess.Popen(["docker","exec","-i",PG,"psql","-U","postgres","-d","postgres","-At","-v","ON_ERROR_STOP=1"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    try:
        claims=json.dumps({"sub":MANAGER})
        holder.stdin.write("SET application_name='step08-holder'; BEGIN; SELECT set_config('request.jwt.claims','"+claims+"',true); SELECT public.ff_ui_publish(40); SELECT public.ff_content_publish(50);\n")
        holder.stdin.flush()
        wait_for(lambda: sql("""SELECT count(*) FROM pg_locks l JOIN pg_stat_activity a USING(pid)
          WHERE a.application_name='step08-holder' AND relation IN('public.ff_ui_versions'::regclass,'public.ff_content_versions'::regclass)
          AND mode='ShareRowExclusiveLock' AND granted AND a.state='idle in transaction'""")=="2","manager owns both release locks")
        with ThreadPoolExecutor(max_workers=2) as pool:
            fd=pool.submit(call,"ff_ui_control_trial",{"p_id":41,"p_accounts":[WORKER],"p_hours":1},MANAGER)
            fc=pool.submit(call,"ff_step08_content_trial",{"p_id":51,"p_accounts":[WORKER],"p_hours":1},MANAGER)
            try:
                wait_for(lambda: sql("""SELECT count(*) FROM pg_locks
                  WHERE relation IN('public.ff_ui_versions'::regclass,'public.ff_content_versions'::regclass)
                  AND mode='ShareRowExclusiveLock' AND NOT granted""")=="2","both independent trial RPCs blocked by publication")
            finally:
                holder.stdin.write("COMMIT;\n\\q\n");holder.stdin.flush()
            for future in (fd,fc):
                status,body=future.result(timeout=15)
                assert status==400,(status,body)
        assert holder.wait(timeout=10)==0,holder.stderr.read()
        assert sql("SELECT count(*) FROM ff_ui_versions WHERE id IN(40,41) AND published_at IS NOT NULL")=="1"
        assert sql("SELECT count(*) FROM ff_content_versions WHERE id IN(50,51) AND published_at IS NOT NULL")=="1"
        assert sql("SELECT count(*) FROM ff_ui_trials")=="0"
        assert sql("SELECT count(*) FROM ff_private.step08_content_trials")=="0"
        assert sql("SELECT count(*) FROM ff_audit_log WHERE action IN('a07_design_publish','step08_content_publish')")=="2"
        print("PASS STEP08 real independent HTTP release/trial race: both waiting locks observed; stale trials rejected; two atomic releases and no trial writes",flush=True)
    finally:
        if holder.poll() is None:
            holder.kill();holder.wait(timeout=10)
    # F7/F8 exact manager wrappers in a DISPOSABLE database. Source projections
    # are stubs for authorization/lock timing only, not actual catalog acceptance.
    import re
    preview_defs=re.findall(r"CREATE OR REPLACE FUNCTION ff_private\.ff360_[\s\S]*?\$function\$\s*;",(ROOT/"supabase/ff360-f7-f8-manager-preview-session-recheck.sql").read_text())
    assert len(preview_defs)==6
    SESSION="10000000-0000-4000-8000-000000000007"
    sql("""
ALTER TABLE auth.users ADD COLUMN deleted_at timestamptz, ADD COLUMN banned_until timestamptz;
CREATE TABLE auth.sessions(id uuid PRIMARY KEY,user_id uuid,created_at timestamptz,not_after timestamptz);
CREATE TABLE ff_private.step12_staff_session_cutoffs(user_id uuid PRIMARY KEY,not_before timestamptz);
CREATE FUNCTION ff_private.ff360_is_operating_branch(b uuid) RETURNS boolean LANGUAGE sql STABLE AS $qa_stub$SELECT EXISTS(SELECT FROM public.ff_branches WHERE id=b AND active)$qa_stub$;
CREATE FUNCTION public.ff_business_date(t timestamptz) RETURNS date LANGUAGE sql STABLE AS $qa_stub$SELECT (t AT TIME ZONE 'Asia/Aden')::date$qa_stub$;
CREATE FUNCTION ff_private.ff360_pos_preview_totals(jsonb,jsonb) RETURNS jsonb LANGUAGE plpgsql AS $qa_stub$BEGIN PERFORM pg_advisory_xact_lock(987654321); RETURN '{"mode":"pos_preview_only","financial_posting":false}'::jsonb;END$qa_stub$;
CREATE FUNCTION ff_private.ff360_pos_linked_preview_projection(uuid,text,uuid) RETURNS jsonb LANGUAGE sql AS $qa_stub$SELECT '{"mode":"linked_pos_preview_only","financial_posting":false}'::jsonb$qa_stub$;
CREATE FUNCTION ff_private.ff360_gl_opening_import_preview(jsonb) RETURNS jsonb LANGUAGE sql AS $qa_stub$SELECT '{"posting_allowed":false}'::jsonb$qa_stub$;
CREATE FUNCTION ff_private.ff360_inventory_opening_import_preview(jsonb) RETURNS jsonb LANGUAGE sql AS $qa_stub$SELECT '{"posting_allowed":false}'::jsonb$qa_stub$;
CREATE FUNCTION ff_private.ff360_material_master_intake_preview(text,jsonb) RETURNS jsonb LANGUAGE sql AS $qa_stub$SELECT '{"mode":"reference_intake_preview_only","registration_allowed":false,"activation_allowed":false,"posting_allowed":false,"requires_operating_approval":true}'::jsonb$qa_stub$;
CREATE FUNCTION ff_private.ff360_structural_master_intake_preview(text,jsonb) RETURNS jsonb LANGUAGE sql AS $qa_stub$SELECT jsonb_build_object('mode','structural_master_preview_only','domain',$1,'registration_allowed',false,'activation_allowed',false,'posting_allowed',false,'requires_operating_approval',true)$qa_stub$;
""" + f"""
INSERT INTO auth.sessions VALUES('{SESSION}','{MANAGER}',clock_timestamp()-interval '1 hour',clock_timestamp()+interval '1 hour');
""" + "\n".join(preview_defs))
    prefix=f"'{MANAGER}'::uuid,'{SESSION}'::uuid,"
    manager_calls=[
        ("ff360_pos_preview_manager",f"'{BRANCH}'::uuid,'[]'::jsonb,'{{}}'::jsonb","pos_preview_only"),
        ("ff360_pos_linked_preview_manager",f"'{BRANCH}'::uuid,'delivery','{BRANCH}'::uuid","linked_pos_preview_only"),
        ("ff360_opening_preview_manager","'gl','{}'::jsonb","preview_only"),
        ("ff360_material_master_intake_manager","'fixture','[]'::jsonb","reference_intake_preview_only"),
        ("ff360_structural_master_intake_manager","'fixture','[]'::jsonb","structural_master_preview_only")]
    for name,args,mode in manager_calls:
        value=json.loads(sql("SELECT ff_private."+name+"("+prefix+args+")"))
        assert value.get("mode")==mode,(name,"positive wrapper mismatch")
        print("PASS F7/F8 isolated manager wrapper positive:",name,flush=True)
    pos_expr="ff_private.ff360_pos_preview_manager("+prefix+manager_calls[0][1]+")"
    def denied_expr(expr):
        return "DO $qa$ BEGIN PERFORM "+expr+"; RAISE EXCEPTION 'invalid session allowed'; EXCEPTION WHEN insufficient_privilege THEN NULL; END $qa$;"
    for revoke in ("expiry","cutoff","branch"):
        holder=subprocess.Popen(["docker","exec","-i",PG,"psql","-U","postgres","-d","postgres","-At","-v","ON_ERROR_STOP=1"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
        try:
            holder.stdin.write("SET application_name='ff360-preview-holder'; BEGIN; SELECT pg_advisory_xact_lock(987654321);\n")
            holder.stdin.flush()
            wait_for(lambda:sql("SELECT count(*) FROM pg_locks l JOIN pg_stat_activity a USING(pid) WHERE a.application_name='ff360-preview-holder' AND locktype='advisory' AND granted AND a.state='idle in transaction'")=="1","preview lock held")
            sql(f"UPDATE auth.sessions SET not_after=clock_timestamp()+interval '1 hour' WHERE id='{SESSION}'; DELETE FROM ff_private.step12_staff_session_cutoffs WHERE user_id='{MANAGER}'; UPDATE public.ff_branches SET active=true WHERE id='{BRANCH}'")
            if revoke=="expiry":
                sql(f"UPDATE auth.sessions SET not_after=clock_timestamp()+interval '3 seconds' WHERE id='{SESSION}'")
            with ThreadPoolExecutor(max_workers=1) as pool:
                future=pool.submit(sql,"SET application_name='ff360-preview-waiter'; "+denied_expr(pos_expr))
                try:
                    wait_for(lambda:sql("SELECT count(*) FROM pg_locks l JOIN pg_stat_activity a USING(pid) WHERE a.application_name='ff360-preview-waiter' AND locktype='advisory' AND NOT granted")=="1","preview waiting after initial authorization")
                    if revoke=="expiry":
                        wait_for(lambda:sql(f"SELECT (not_after<=clock_timestamp())::text FROM auth.sessions WHERE id='{SESSION}'")=="true","session wall-clock expiry")
                    elif revoke=="cutoff":
                        sql(f"INSERT INTO ff_private.step12_staff_session_cutoffs VALUES('{MANAGER}',clock_timestamp())")
                    else:
                        sql(f"UPDATE public.ff_branches SET active=false WHERE id='{BRANCH}'")
                finally:
                    holder.stdin.write("COMMIT;\n\\q\n");holder.stdin.flush()
                future.result(timeout=15)
            assert holder.wait(timeout=10)==0,holder.stderr.read()
            print("PASS F7/F8 isolated preview in-flight denial:",revoke,flush=True)
        finally:
            if holder.poll() is None:
                holder.kill();holder.wait(timeout=10)
    sql(f"UPDATE auth.sessions SET not_after=clock_timestamp()+interval '1 hour' WHERE id='{SESSION}'; DELETE FROM ff_private.step12_staff_session_cutoffs WHERE user_id='{MANAGER}'; UPDATE public.ff_branches SET active=true WHERE id='{BRANCH}'")
    assert json.loads(sql("SELECT "+pos_expr))["mode"]=="pos_preview_only"
    print("PASS F7/F8 isolated recovery with valid session and scope; no actual manager account or data used",flush=True)

    # F9: actual HR functions and trigger in the disposable database. This
    # fixture tests the workflow, not live staff cards or payroll authorization.
    hr_defs=re.findall(r"CREATE OR REPLACE FUNCTION ff_private\.ff360_hr_[\s\S]*?\$function\$\s*;",(ROOT/"supabase/ff360-f9-attendance-review-session-recheck.sql").read_text())
    scope_defs=re.findall(r"CREATE FUNCTION ff_private\.ff360_pos_draft_scope_current\([\s\S]*?\$scope\$\s*;",(ROOT/"supabase/ff360-f7-pos-draft-session-recheck.sql").read_text())
    assert len(hr_defs)==2 and len(scope_defs)==1
    STAFF="10000000-0000-4000-8000-000000000009"
    REQUEST1="10000000-0000-4000-8000-000000000010"
    REQUEST2="10000000-0000-4000-8000-000000000011"
    REQUEST3="10000000-0000-4000-8000-000000000012"
    sql("""
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $qa_stub$SELECT coalesce(nullif(current_setting('request.jwt.claims',true),'')::jsonb,'{}'::jsonb)$qa_stub$;
CREATE FUNCTION ff_private.ff360_manager_context(b uuid) RETURNS boolean LANGUAGE sql STABLE AS $qa_stub$SELECT EXISTS(SELECT FROM public.ff_profiles WHERE user_id=auth.uid() AND active AND role='manager') AND (b IS NULL OR ff_private.ff360_is_operating_branch(b))$qa_stub$;
CREATE TABLE public.ff_staff(id uuid PRIMARY KEY,active boolean,branch_id uuid,role text);
CREATE TABLE ff_private.ff360_hr_identity_candidates(employee_code text PRIMARY KEY,state text,staff_id uuid);
CREATE TABLE ff_private.ff360_hr_day_reviews(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),request_id uuid UNIQUE NOT NULL,request_hash text NOT NULL,employee_code text NOT NULL,staff_id uuid NOT NULL,branch_id uuid NOT NULL,work_day date NOT NULL,day_status text NOT NULL,evidence_ref text NOT NULL,approval_ref text NOT NULL,reviewed_by uuid NOT NULL,supersedes uuid UNIQUE REFERENCES ff_private.ff360_hr_day_reviews(id));
""" + f"""
INSERT INTO public.ff_staff VALUES('{STAFF}',true,'{BRANCH}','cashier');
INSERT INTO ff_private.ff360_hr_identity_candidates VALUES('QA-HR-EMP','verified','{STAFF}');
""" + "\n".join(scope_defs+hr_defs) + """
CREATE TRIGGER qa_hr_guard BEFORE INSERT ON ff_private.ff360_hr_day_reviews FOR EACH ROW EXECUTE FUNCTION ff_private.ff360_hr_day_review_guard();
""")
    hr_claims=json.dumps({"sub":MANAGER,"session_id":SESSION,"role":"authenticated"},separators=(",",":"))
    hr_prefix="SET request.jwt.claims='"+hr_claims+"'; "
    day="public.ff_business_date(clock_timestamp())"
    def hr_expr(req,status="present",prior="NULL"):
        return f"ff_private.ff360_hr_review_day_dev('{req}','{BRANCH}','QA-HR-EMP',{day},'{status}','QA evidence','QA approval',{prior})"
    first=sql(hr_prefix+"SELECT "+hr_expr(REQUEST1)).splitlines()[-1]
    assert sql(hr_prefix+"SELECT "+hr_expr(REQUEST1)).splitlines()[-1]==first
    assert sql("SELECT count(*) FROM ff_private.ff360_hr_day_reviews")=="1"
    second=sql(hr_prefix+"SELECT "+hr_expr(REQUEST2,"rest_day_review","'"+first+"'")).splitlines()[-1]
    assert second!=first
    assert sql("SELECT count(*) FROM ff_private.ff360_hr_day_reviews")=="2"
    assert sql(f"SELECT day_status FROM ff_private.ff360_hr_day_reviews WHERE id='{second}' AND supersedes='{first}'")=="rest_day_review"
    # A changed payload for an existing request and a second correction of the
    # original evidence must not create an additional row.
    for expr,condition in [(hr_expr(REQUEST1,"absence_review"),"unique_violation"),(hr_expr(REQUEST3,"leave_review","'"+first+"'"),"invalid_parameter_value")]:
        sql(hr_prefix+"DO $qa$ BEGIN PERFORM "+expr+"; RAISE EXCEPTION 'invalid review accepted'; EXCEPTION WHEN "+condition+" THEN NULL; END $qa$;")
    assert sql("SELECT count(*) FROM ff_private.ff360_hr_day_reviews")=="2"
    print("PASS F9 isolated attendance review, exact replay, correction, changed payload and stale revision denial",flush=True)
    # Hold the request lock, revoke the session only after the authorized
    # caller has reached the lock, then confirm denial and no extra row.
    holder=subprocess.Popen(["docker","exec","-i",PG,"psql","-U","postgres","-d","postgres","-At","-v","ON_ERROR_STOP=1"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    try:
        holder.stdin.write(f"SET application_name='ff360-hr-holder'; BEGIN; SELECT pg_advisory_xact_lock(hashtextextended('ff360-hr-review:{REQUEST3}',0));\n")
        holder.stdin.flush()
        wait_for(lambda:sql("SELECT count(*) FROM pg_locks l JOIN pg_stat_activity a USING(pid) WHERE a.application_name='ff360-hr-holder' AND locktype='advisory' AND granted AND a.state='idle in transaction'")=="1","HR request lock")
        with ThreadPoolExecutor(max_workers=1) as pool:
            future=pool.submit(sql,"SET application_name='ff360-hr-waiter'; "+hr_prefix+denied_expr(hr_expr(REQUEST3,"leave_review","'"+second+"'")))
            try:
                wait_for(lambda:sql("SELECT count(*) FROM pg_locks l JOIN pg_stat_activity a USING(pid) WHERE a.application_name='ff360-hr-waiter' AND locktype='advisory' AND NOT granted")=="1","HR authorized caller waiting")
                sql(f"INSERT INTO ff_private.step12_staff_session_cutoffs VALUES('{MANAGER}',clock_timestamp())")
            finally:
                holder.stdin.write("COMMIT;\n\\q\n");holder.stdin.flush()
            future.result(timeout=15)
        assert holder.wait(timeout=10)==0,holder.stderr.read()
        assert sql("SELECT count(*) FROM ff_private.ff360_hr_day_reviews")=="2"
        print("PASS F9 isolated in-flight revocation leaves historical reviews unchanged",flush=True)
    finally:
        if holder.poll() is None:
            holder.kill();holder.wait(timeout=10)
    sql(f"DELETE FROM ff_private.step12_staff_session_cutoffs WHERE user_id='{MANAGER}'")
    third=sql(hr_prefix+"SELECT "+hr_expr(REQUEST3,"leave_review","'"+second+"'")).splitlines()[-1]
    assert third not in (first,second)
    assert sql("SELECT count(*) FROM ff_private.ff360_hr_day_reviews")=="3"
    print("PASS F9 isolated authorized recovery; no actual attendance or payroll data used",flush=True)

except Exception:
    for name in (PG,REST):
        subprocess.run(["docker","logs",name],check=False)
    raise
finally:
    for name in (REST,PG):
        subprocess.run(["docker","rm","-f",name],check=False,stdout=subprocess.DEVNULL)
    subprocess.run(["docker","network","rm",NETWORK],check=False,stdout=subprocess.DEVNULL)
