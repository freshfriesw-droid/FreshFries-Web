"""Section permissions of ff_a10_reporting_center on synthetic data (Issue #62).

Run on the same ISOLATED copy, after a10_report_independent_check.py has filled it. Every section is removed once and
left alone once for seven roles; amounts, notes, names and grievances must not appear without their permission.
It changes that copy's rows: never point it at a real database.

  FF_QA_ISOLATED=yes FF_QA_PSQL="psql -d isolated_copy" python3 supabase/tests/a10_report_section_permission_check.py
"""
import os,shlex,sys
if os.environ.get('FF_QA_ISOLATED')!='yes':sys.exit('Set FF_QA_ISOLATED=yes only for an isolated copy.')
PSQL=shlex.split(os.environ['FF_QA_PSQL'])
import json,subprocess
def q(s):
    r=subprocess.run(PSQL+['-v','ON_ERROR_STOP=1','-qAt'],input=s,text=True,capture_output=True);return r.stdout if not r.returncode else 'ERR '+r.stderr
if q("select count(*) from public.ff_orders where order_number>900 or created_at>='2020-04-01'").strip()!='0':sys.exit('This database holds other orders; stopped.')
x=q("""truncate public.ff_luxe_driver_feedback,ff_private.a10_cashier_coordination,public.ff_luxe_driver_grievances,public.ff49_order_details;delete from public.ff41_cases where kind='staff_grievance';
insert into public.ff_luxe_driver_feedback(id,order_id,driver_user_id,customer_service_stars,note,created_at) select row_number() over(),t.order_id,l.user_id,2,'SECRET-NOTE',o.created_at from public.ff38_delivery_tasks t join public.ff38_driver_links l using(driver_id) join public.ff_orders o on o.id=t.order_id limit 60;
insert into ff_private.a10_cashier_coordination(order_id,stars,note,created_at) select id,2,'SECRET-NOTE',created_at from public.ff_orders limit 60;update public.ff51_driver_ratings set note='SECRET-NOTE';update public.ff_orders set rating_note='SECRET-NOTE';
insert into public.ff49_order_details(order_id,customer_name) select id,'SECRET-NAME' from public.ff_orders;update public.ff41_cases set description='SECRET-DESC';
insert into public.ff41_cases(id,kind,branch_id,subject,status,created_at) select gen_random_uuid(),'staff_grievance',id,'SECRET-GRIEVANCE','open','2020-03-05 12:00+03' from public.ff_branches where code like 'qb%';
insert into public.ff_luxe_driver_grievances(id,driver_user_id,category,details,status,created_at) select row_number() over(),user_id,'x','SECRET-DETAIL-'||user_id,'open','2020-03-05 12:00+03' from public.ff38_driver_links;update public.ff_order_items set a10_offer_name='offer' where random()<.3;""");assert not x,x
ppl=[x.split('|') for x in q("select distinct on(role) role,user_id from public.ff_profiles order by role,display_name").split('\n') if x]
MONEY={'net','item_sales','delivery_fees','discounts_estimate','average_order','revenue','registered_value','invoiced_value','total_amount','invoice_value','delivery_fees_due','cash_due','cash_received','confirmed_received','confirmed_delivery_fees','confirmed_difference','draft_received','fee_collection_confirmed'}
OWN={'ratings':{'rating_avg','rating_min','rating_max','average_rating','average_stars','stars','rating','customer_service_stars'},'attendance':{'work_hours'},'cases':{'subject','details'},'areas':{'phone_masked','area_name','new_customers','repeat_customers'},'staff':{'staff_name'},'comparisons':{'previous_week_average'},'approval':{'approval'},'analytics':{'hour_of_day','work_day'},'items':{'item_name','offer_name'},'orders':{'reason','avg_response_seconds','three_minute'},'drivers':{'assigned'},'branches':{'branch_rows'}}
def keys(o,p=()):
    if isinstance(o,dict):
        for k,v in o.items():
            yield k,p;yield from keys(v,p+(k,))
    elif isinstance(o,list):
        for v in o:yield from keys(v,p)
n=0;bad=set();seen=set()
for role,u in ppl:
    def run(g):return q("begin;delete from ff_private.a10_report_section_grants;"+''.join(f"insert into ff_private.a10_report_section_grants values('{u}','{s}',false);" for s in g)+f"set local request.jwt.claim.sub='{u}';select public.ff_a10_reporting_center('2020-03-01','2020-03-12');rollback;")
    x=run([]);assert not x.startswith('ERR'),(role,x);S=json.loads(x)['available_sections'];print(role,S)
    for gone in [[]]+[[s] for s in S]+[[x for x in S if x!=s] for s in S]:
        x=run(gone)
        if x.startswith('ERR'):assert len(gone)==len(S);continue
        r=json.loads(x);n+=1;left=[s for s in S if s not in gone];assert sorted(r['available_sections'])==sorted(left)
        txt=json.dumps(r);money='finance' in left or role=='driver' and 'drivers' in left
        for k,p in keys(r):
            seen.add(k)
            if k in MONEY and not money:bad.add((role,'money',k,p))
            for s,o in OWN.items():
                if k in o and s not in left and not(k=='work_day' and p and p[0]=='comparison'):bad.add((role,s+' not allowed',k,p))
        if role!='manager':
            for w in('SECRET-NOTE','SECRET-NAME','SECRET-GRIEVANCE'):
                if w in txt:bad.add((role,'private text',w,()))
        if role=='driver' and txt.count('SECRET-DETAIL-')!=txt.count('SECRET-DETAIL-'+u):bad.add((role,'other driver','',()))
        if 'SECRET-DESC' in txt:bad.add((role,'case text','',()))
    assert run(S).startswith('ERR'),'all removed must be refused'
print('reports checked',n,'never seen:',sorted((MONEY|set().union(*OWN.values()))-seen))
for b in sorted(bad,key=str):print(b)
sys.exit(bool(bad))
