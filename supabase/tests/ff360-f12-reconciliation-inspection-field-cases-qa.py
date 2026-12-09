"""Run the exact catalog extension in disposable PostgreSQL only."""
import os,subprocess,json
from pathlib import Path
assert (os.environ.get('PGHOST'),os.environ.get('PGUSER'),os.environ.get('PGDATABASE'),os.environ.get('PGPASSWORD'))==('localhost','postgres','ff360_qa','ephemeral-ci-only')
root=Path(__file__).resolve().parents[2]
candidate=(root/'supabase/ff360-f12-reconciliation-inspection-field-cases.sql').read_text()
def sql(q,ok=True):
 r=subprocess.run(['psql','-Atq','-v','ON_ERROR_STOP=1'],input=q,text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
 if ok and r.returncode:raise AssertionError(r.stderr)
 if not ok:assert r.returncode,r.stdout
 return r.stdout.strip(),r.stderr
sql("""CREATE TABLE public.ff47_test_catalog (sort_order int NOT NULL,category_key text NOT NULL,test_key text PRIMARY KEY CHECK(test_key ~ '^[a-z0-9_]{3,60}$'),category_name text NOT NULL,title text NOT NULL,expected text NOT NULL,priority text NOT NULL CHECK(priority IN('critical','high','medium')),active boolean NOT NULL);
INSERT INTO public.ff47_test_catalog VALUES(330,'security','reset_lock','security','legacy','legacy evidence','critical',true),(380,'release','manager_signoff','release','signoff','signoff evidence','critical',true);
CREATE TABLE public.qa_original_catalog AS SELECT * FROM public.ff47_test_catalog;
CREATE TABLE public.qa_prior_run_cases(test_key text PRIMARY KEY,state text);
INSERT INTO public.qa_prior_run_cases VALUES('manager_signoff','not_tested'),('reset_lock','passed');""")
sql(candidate);sql(candidate)
expected=["ff360_f11_inspection_preview_summary","ff360_f7_driver_custody_reconcile","ff360_f8_recipe_cost_evidence","ff360_f9_leave_month_scope"]
actual=json.loads(sql("SELECT jsonb_agg(test_key ORDER BY sort_order) FROM public.ff47_test_catalog WHERE sort_order BETWEEN 331 AND 334;")[0])
assert actual==expected
assert sql("SELECT count(*) FROM public.ff47_test_catalog;")[0]=='6'
assert sql("SELECT count(*) FROM (SELECT * FROM public.qa_original_catalog EXCEPT SELECT * FROM public.ff47_test_catalog) x;")[0]=='0'
assert sql("SELECT count(*) FROM public.qa_prior_run_cases;")[0]=='2'
assert sql("SELECT state FROM public.qa_prior_run_cases WHERE test_key='reset_lock';")[0]=='passed'
assert sql("SELECT count(*) FROM public.ff47_test_catalog WHERE active AND sort_order>=380 AND test_key<>'manager_signoff';")[0]=='0'
# Refuse both conflicting key and conflicting sort order without replacing prior definitions.
sql("UPDATE public.ff47_test_catalog SET title='QA conflicting title' WHERE test_key='ff360_f11_inspection_preview_summary';")
assert 'field case mismatch' in sql(candidate,False)[1]
assert sql("SELECT title FROM public.ff47_test_catalog WHERE test_key='ff360_f11_inspection_preview_summary';")[0]=='QA conflicting title'
sql("DELETE FROM public.ff47_test_catalog WHERE test_key='ff360_f11_inspection_preview_summary'; INSERT INTO public.ff47_test_catalog VALUES(331,'qa','qa_collision','qa','qa','qa','critical',true);")
assert 'sort order collision' in sql(candidate,False)[1]
assert sql("SELECT count(*) FROM public.ff47_test_catalog WHERE test_key='qa_collision';")[0]=='1'
print('PASS exact FF47 field extension: four derived cases, idempotency, original catalog and prior run preserved, key/order conflict denied; synthetic PostgreSQL only')
