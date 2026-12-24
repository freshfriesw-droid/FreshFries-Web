"""Independent check of ff_private.a10_report_core on synthetic data (Issue #62).

Fills an ISOLATED copy with generated orders, additions, drivers, settlements, ratings, cases, reservations and shifts,
then calculates every total and section again in Python and compares them for seven roles, filters and three periods.
It EMPTIES those tables first: never point it at a real database.

  FF_QA_ISOLATED=yes FF_QA_PSQL="psql -d isolated_copy" python3 supabase/tests/a10_report_independent_check.py [seed]
"""
import os,shlex
import json,random,subprocess,sys,uuid
from datetime import datetime,timedelta,timezone,date
from decimal import Decimal as D,ROUND_HALF_UP,ROUND_FLOOR
from collections import defaultdict,Counter
if os.environ.get('FF_QA_ISOLATED')!='yes':sys.exit('Set FF_QA_ISOLATED=yes only for an isolated copy; its tables are emptied.')
PSQL=shlex.split(os.environ['FF_QA_PSQL']);R=random.Random(int(sys.argv[1]) if len(sys.argv)>1 else 7)
TZ=timezone(timedelta(hours=3))
def psql(sql):
    r=subprocess.run(PSQL+['-v','ON_ERROR_STOP=1','-qAt'],input=sql,text=True,capture_output=True)
    if r.returncode:sys.exit(r.stderr[:1500])
    return r.stdout
U=lambda:str(uuid.UUID(int=R.getrandbits(128)))
class Half(tuple):pass # An exact half may round either way: the server divides with 16 decimals, or in binary for the percentile.
def rnd(x,n):
    if x is None:return None
    u=D(1).scaleb(-n);lo=D(x).quantize(u,ROUND_FLOOR)
    return Half((lo,lo+u)) if abs(D(x)-lo-u/2)<D('1e-9') else D(x).quantize(u,ROUND_HALF_UP)
def same(e,c):
    if isinstance(e,Half):return c in e
    if isinstance(e,dict):return isinstance(c,dict) and e.keys()==c.keys() and all(same(e[k],c[k]) for k in e)
    if isinstance(e,list):return isinstance(c,list) and len(e)==len(c) and all(map(same,e,c))
    return e==c
avg=lambda v:(sum(v,D(0))/len(v)) if v else None
def bday(t):t=t.astimezone(TZ);return t.date() if t.hour>=8 else t.date()-timedelta(1)
mins=lambda a,b:D((b-a)//timedelta(microseconds=1))/D(60000000)
T={k:[] for k in 'ff_branches ff_profiles ff_user_branches ff_drivers ff38_driver_links ff_orders ff38_delivery_tasks ff_order_items ff49_order_details ff38_order_additions ff38_order_addition_items ff49_cashier_receipts ff38_dispatch_offers ff42_driver_settlements ff51_driver_ratings ff41_cases ff49_reservations ff76_driver_work_sessions ff51_driver_breaks ff49_manual_dispatch_audit ff_audit_log'.split()};fee=[]
B=[{'id':U(),'code':'qb%d'%i,'name':'فرع %d'%i,'active':True} for i in range(3)];T['ff_branches']=B
def prof(role,i,bs):
    p={'user_id':U(),'display_name':f'{role} {i}','role':role,'active':True};T['ff_profiles'].append(p)
    T['ff_user_branches']+=[{'user_id':p['user_id'],'branch_id':b['id']} for b in bs];return p['user_id']
M=prof('manager',0,[]);SUP=prof('supervisor',0,B[:1]);SUP2=prof('supervisor',1,B[1:]);CS=[prof('customer_service',i,B) for i in range(3)];CA=[prof('cashier',i,[B[i]]) for i in range(3)]
ASM=prof('assembly',0,B[:1]);KIT=[prof('burger_kitchen',i,B[:1]) for i in range(2)];T['ff_v9_assembly_access']=[{'user_id':ASM,'branch_id':B[0]['id'],'enabled':True}]
DR=[];DU={}
for i in range(7):
    d={'id':U(),'name':'موصل %d'%i,'branch_id':B[i%3]['id'],'active':True};DR.append(d);u=prof('driver',i,[]);DU[u]=d;T['ff38_driver_links'].append({'user_id':u,'driver_id':d['id']})
areas=['حدة','شميلة','Hadda','hadda ','  ',None,'السبعين'];items=['بطاط','برجر','صوص','Cola'];base=datetime(2020,3,1,0,0,tzinfo=TZ)
phones=['77%07d'%i for i in range(40)]
forms=[lambda p:p,lambda p:'+967'+p,lambda p:'00967'+p,lambda p:'967 '+p[:3]+' '+p[3:]]
O=[]
for n in range(900):
    b=R.choice(B);c=base+timedelta(seconds=R.randrange(12*86400));ph=R.choice(phones);st=R.choices(['delivered','cancelled','new','sent'],[70,12,9,9])[0]
    it=[(R.choice(items),R.randint(1,4),R.choice([500,750,1500])) for _ in range(R.randint(1,3))];tot=sum(q*p for _,q,p in it);f=R.choice([0,300,500,800]);disc=R.choice([0,0,0,100])
    ds=[d for d in DR if d['branch_id']==b['id']];d=R.choice(ds) if st in('delivered','sent') or st=='cancelled' and R.random()<.5 else None
    o={'id':U(),'order_number':n+1,'branch_id':b['id'],'phone_snapshot':R.choice(forms)(ph) if R.random()<.93 else None,'area_snapshot':R.choice(areas),'delivery_fee':f,'items_total':tot,'total':tot+f-disc,'status':st,'order_type':'delivery' if R.random()<.95 else 'pickup','created_at':c,'created_by':R.choice(CS),'business_date':bday(c),'rating':R.choice([None,None,1,2,3,4,5]) if st=='delivered' else None,'driver_id':d and d['id'],'sent_at':c+timedelta(seconds=R.randint(5,900)) if st!='new' else None,'delivered_at':None,'cancel_reason':'سبب' if st=='cancelled' else None}
    o['_p']=ph if o['phone_snapshot'] else None;o['_items']=it;o['_t']=None
    o['_offers']=[R.choice([None,None,'عرض أ','عرض ب']) for _ in it];o['_name']=R.choice([None,' ','عميل %s '%ph[-2:]]) if ph else None
    T['ff49_order_details'].append({'order_id':o['id'],'customer_name':o['_name']})
    for (nme,q,p),of in zip(it,o['_offers']):T['ff_order_items'].append({'order_id':o['id'],'item_name':nme,'quantity':q,'unit_price':p,'line_total':q*p,'a10_offer_name':of})
    if d:
        a=c+timedelta(seconds=R.randint(30,1200));pk=a+timedelta(seconds=R.randint(60,1500));ar=pk+timedelta(seconds=R.randint(60,2400));dl=ar+timedelta(seconds=R.randint(10,600))
        depth=4 if st=='delivered' else R.randint(1,3)
        t={'order_id':o['id'],'driver_id':d['id'],'phase':'x','cashier_stage':'x','assigned_at':a,'picked_up_at':pk if depth>1 else None,'arrived_at':ar if depth>2 else None,'delivered_at':dl if st in('delivered','cancelled') else None}
        if st=='delivered':o['delivered_at']=dl
        T['ff38_delivery_tasks'].append(t);o['_t']=t
    o['_adds']=[]
    for _ in range(R.choice([0,0,0,1,2])):
        ad={'id':U(),'order_id':o['id'],'status':R.choice(['invoiced','invoiced','pending']),'created_at':c+timedelta(minutes=5)};ai=[(R.choice(items),R.randint(1,2),R.choice([300,500]))];ad['amount']=sum(q*p for _,q,p in ai);ad['invoiced_at']=ad['created_at']+timedelta(minutes=R.randint(1,20)) if ad['status']=='invoiced' else None
        for nme,q,p in ai:T['ff38_order_addition_items'].append({'addition_id':ad['id'],'item_name':nme,'quantity':q,'unit_price':p})
        T['ff38_order_additions'].append(ad);o['_adds'].append((ad,ai))
    o['_rc']=None;o['_ref']=R.choice(['x','x','x',None,' '])
    if st!='new' and R.random()<.9:
        o['_rc']=CA[B.index(b)];T['ff49_cashier_receipts'].append({'order_id':o['id'],'received_by':o['_rc'],'invoice_ref':o['_ref']})
    o['_of']=[]
    if d:
        for k in range(R.randint(1,3)):
            q={'order_id':o['id'],'driver_id':R.choice(ds)['id'],'status':R.choice(['accepted','rejected','expired']),'offered_at':c,'expires_at':c+timedelta(minutes=R.choice([3,10])),'responded_at':c+timedelta(seconds=R.randint(1,170))};T['ff38_dispatch_offers'].append(q);o['_of'].append(q)
        if R.random()<.4:
            T['ff51_driver_ratings'].append({'order_id':o['id'],'driver_id':d['id'],'stars':R.randint(1,5),'rater_role':'cashier','rated_at':c+timedelta(hours=R.randint(1,30)),'_o':o})
    if R.random()<.06:T['ff41_cases'].append({'id':U(),'kind':'customer_complaint','branch_id':b['id'],'order_id':o['id'],'subject':'s%d'%n,'status':'open','created_by':o['created_by'],'created_at':c+timedelta(hours=2),'_o':o})
    O.append(o)
T['ff_orders']=O;T['ff_drivers']=DR
for d in DR:
    for k in range(12):
        due=R.randint(0,9)*500;s={'id':U(),'settlement_date':date(2020,3,1)+timedelta(k),'branch_id':d['branch_id'],'driver_id':d['id'],'cash_due':due,'cash_received':max(0,due-R.choice([0,0,200])),'status':R.choice(['closed','closed','draft'])};T['ff42_driver_settlements'].append(s)
        s['_f']=None
        if s['status']=='closed' and R.random()<.7:
            for z in range(R.randint(1,2)):s['_f']=R.randint(1,9)*100;fee.append({'id':len(fee)+1,'settlement_id':s['id'],'amount':s['_f']})
        t=base+timedelta(days=k,hours=R.randint(8,20),minutes=R.randint(0,59));e=t+timedelta(minutes=R.randint(30,420));w={'id':len(T['ff76_driver_work_sessions'])+1,'driver_id':d['id'],'checked_in_at':t,'checked_out_at':e,'_b':[]}
        T['ff76_driver_work_sessions'].append(w)
        if R.random()<.6:
            x=t+timedelta(minutes=R.randint(1,20));br={'driver_id':d['id'],'started_at':x,'ended_at':x+timedelta(minutes=R.randint(1,9))};T['ff51_driver_breaks'].append(br);w['_b'].append(br)
for n in range(60):
    c=base+timedelta(seconds=R.randrange(12*86400));T['ff49_reservations'].append({'branch_id':R.choice(B)['id'],'status':R.choice(['collected','cancelled','new']),'created_at':c,'created_by':R.choice(CS)})
# Burger tickets: two kitchen accounts share a branch, and some orders have two tickets or none.
KR=random.Random(repr(sys.argv[1:]));T['ff_burger_tickets']=[{'branch_id':o['branch_id'],'order_kind':'delivery','delivery_order_id':o['id'],'kitchen_id':KR.choice(KIT+[None]),'status':'sent','sent_at':o['created_at']} for o in O if o['branch_id']==B[0]['id'] for _ in range(KR.choice([0,1,1,2]))]
# Dispatch evidence: manual requests, and who assigned each order, including events that must not count.
for x in T['ff38_dispatch_offers']:x['id']=str(uuid.UUID(int=KR.getrandbits(128)))
for o in O:
    o['_man']=[];o['_ev']=[]
    if KR.random()<.25:
        for _ in range(KR.choice([1,1,2])):
            m={'id':len(T['ff49_manual_dispatch_audit'])+1,'order_id':o['id'],'target_driver_id':KR.choice(DR)['id'],'reason':'QA','actor_id':M,'dispatch_state':'x','created_at':o['created_at']};T['ff49_manual_dispatch_audit'].append(m);o['_man'].append(m)
    for _ in range(KR.choice([0,1,1,2])):
        q=KR.choice(o['_of']) if o['_of'] else None;kind=KR.choice(['cumulative','offer']);wrong=KR.random()<.1
        v={'kind':kind,'mode':KR.choice(['automatic','manual']),'special':KR.random()<.3,'driver_id':q['driver_id'] if q else KR.choice(DR)['id'],'offer_id':q['id'] if q and kind=='offer' else None}
        e={'id':len(T['ff_audit_log'])+1,'actor_id':M,'action':'step10_dispatch_evidence' if KR.random()<.93 else 'other','entity_type':'dispatch_report_evidence','entity_id':o['id'],'branch_id':KR.choice([b['id'] for b in B if b['id']!=o['branch_id']]) if wrong else o['branch_id'],'details':v,'created_at':o['created_at']}
        T['ff_audit_log'].append(e)
        if not wrong and e['action']!='other':o['_ev'].append((v,q))
enc=lambda rows:json.dumps([{k:(v.isoformat() if isinstance(v,(datetime,date)) else v) for k,v in r.items() if k[0]!='_'} for r in rows],ensure_ascii=False)
if psql("select count(*) from public.ff_orders where order_number>900 or created_at>='2020-04-01'").strip()!='0':sys.exit('This database holds other orders; stopped.')
q='begin;'+''.join(f'truncate public.{t};' for t in T)+'truncate ff_private.a10_fee_evidence;'
for t,rows in [('public.'+k,v) for k,v in T.items()]+[('ff_private.a10_fee_evidence',fee)]:
    if not rows:continue
    cols=sorted({k for r in rows for k in r if k[0]!='_'});cl=','.join(cols)
    q+=f"insert into {t}({cl}) select {cl} from jsonb_populate_recordset(null::{t},$j${enc(rows)}$j$::jsonb);\n"
psql(q+'commit;')
first={}
for o in sorted(O,key=lambda o:(o['created_at'],o['id'])):
    if o['_p']:first.setdefault(o['_p'],o['id'])
ara=lambda o:(o['area_snapshot'] or '').strip() or 'غير محددة'
KT={(k['delivery_order_id'],k['kitchen_id']) for k in T['ff_burger_tickets']}
def expect(u,role,f,t,br=None,dv=None,staff=None,area=None,item=None,status=None):
    bs={B[i]['id'] for i in range(3)} if role in('manager','customer_service') else {x['branch_id'] for x in T['ff_user_branches'] if x['user_id']==u}
    me=DU.get(u);bs={me['branch_id']} if me else bs
    drv=lambda o:o['_t']['driver_id'] if o['_t'] else o['driver_id']
    part=any(x is not None for x in(staff,area,item,status))
    def flt(o):
        return (staff is None or o['created_by']==staff) and (area is None or ara(o).lower()==area.strip().lower()) and (status is None or (o['status'] not in('delivered','cancelled') if status=='pending' else o['status']==status)) and (item is None or any(x[0].lower()==item.lower() for x in o['_items']) or any(a['status']=='invoiced' and any(x[0].lower()==item.lower() for x in ai) for a,ai in o['_adds']))
    def seen(o):
        h=o['created_at'].astimezone(TZ).hour
        return o['order_type']=='delivery' and not 2<=h<8 and o['branch_id'] in bs and (br is None or o['branch_id']==br) and (role!='customer_service' or o['created_by']==u) and (role!='driver' or drv(o)==me['id']) and (role!='cashier' or o['_rc']==u) and (role!='burger_kitchen' or (o['id'],u) in KT) and (dv is None or drv(o)==dv) and flt(o)
    X=[o for o in O if f<=o['business_date']<=t and seen(o)];dn=[o for o in X if o['status']=='delivered'];cn=[o for o in X if o['status']=='cancelled'];op=[o for o in X if o not in dn and o not in cn]
    add=lambda o:sum(a['amount'] for a,_ in o['_adds'] if a['status']=='invoiced')
    val=lambda o:D(o['total']+add(o));dm=lambda o:mins(o['created_at'],o['delivered_at'])
    late=[o for o in dn if dm(o)>60];rate=[D(o['rating']) for o in X if o['rating']]
    E={}
    srt=sorted(dm(o) for o in dn);p90=None
    if srt:
        k=D('0.9')*(len(srt)-1);i=int(k);p90=srt[i]+(srt[min(i+1,len(srt)-1)]-srt[i])*(k-i)
    has=[o for o in X if o['_p']]
    areas_first={}
    for o in sorted(O,key=lambda o:(o['created_at'],o['id'])):
        if (o['area_snapshot'] or '').strip():areas_first.setdefault(o['area_snapshot'].strip().lower(),o['id'])
    E['totals']=dict(orders=len(X),delivered=len(dn),cancelled=len(cn),pending=len(op),awaiting_assignment=sum(not drv(o) for o in op),late_completed=len(late),late_pending=len(op),late=len(late)+len(op),p90_delivery_minutes=rnd(p90,1),
      avg_assignment_to_delivery_minutes=rnd(avg([mins(o['_t']['assigned_at'],o['delivered_at']) for o in dn]),1),free_delivery=sum(o['delivery_fee']==0 for o in X),new_customers=len({o['_p'] for o in has if first[o['_p']]==o['id']}),repeat_customers=len({o['_p'] for o in has if first[o['_p']]!=o['id']}),new_areas=sum(o['id'] in areas_first.values() for o in X),
      item_sales=sum(o['items_total']+add(o) for o in dn),delivery_fees=sum(o['delivery_fee'] for o in dn),discounts_estimate=sum(o['items_total']+o['delivery_fee']-o['total'] for o in dn),net=sum(map(val,dn)),average_order=rnd(avg(list(map(val,dn))),1),avg_delivery_minutes=rnd(avg(list(map(dm,dn))),1),fastest_minutes=rnd(srt[0],1) if srt else None,
      rating_avg=rnd(avg(rate),2),rating_max=max(rate) if rate else None,rating_min=min(rate) if rate else None,low_ratings=sum(r<=2 for r in rate),cancellation_rate=rnd(D(100*len(cn))/len(X),1) if X else None)
    def grp(key,rows):
        g=defaultdict(list)
        for o in rows:g[key(o)].append(o)
        return g
    cnt=lambda v:(len(v),sum(o['status']=='delivered' for o in v),sum(o['status']=='cancelled' for o in v),sum((val(o) for o in v if o['status']=='delivered'),D(0)))
    E['days']={str(k):cnt(v) for k,v in grp(lambda o:o['business_date'],X).items()}
    E['branch_rows']={k:cnt(v) for k,v in grp(lambda o:o['branch_id'],X).items()}
    E['hourly']={k:len(v) for k,v in grp(lambda o:o['created_at'].astimezone(TZ).hour,X).items()}
    E['areas']={k:(len(v),sum(o['status']=='delivered' for o in v),len({o['_p'] for o in v if o['_p'] and first[o['_p']]==o['id']})) for k,v in grp(ara,X).items()}
    q=defaultdict(lambda:[D(0),D(0)])
    for o in dn:
        for ls in [o['_items']]+[ai for a,ai in o['_adds'] if a['status']=='invoiced']:
            for n,k,p in ls:q[n][0]+=k;q[n][1]+=k*p
    E['items']={k:tuple(v) for k,v in q.items()}
    w={}
    for o in dn:
        for (n,k,p),of in zip(o['_items'],o['_offers']):
            if of:z=w.setdefault(of,[set(),0,0]);z[0].add(o['id']);z[1]+=k;z[2]+=k*p
    E['offer_performance']={k:(len(v[0]),v[1],v[2]) for k,v in w.items()}
    # Lists: the newest (or slowest) rows first, cut at the server's limit.
    bn=lambda o:next(b['name'] for b in B if b['id']==o['branch_id']);new=lambda v:sorted(v,key=lambda o:o['created_at'],reverse=True)
    E['free_delivery_orders']=[(o['order_number'],bn(o),val(o)) for o in new([o for o in X if o['delivery_fee']==0])[:100]]
    E['late_orders']=[(o['order_number'],o['status'],rnd(dm(o),1) if o['status']=='delivered' else None) for o in sorted(late+op,key=lambda o:(o['delivered_at'] or datetime.now(TZ))-o['created_at'],reverse=True)[:100]]
    E['late_orders'].sort(key=lambda x:x[0])
    if role in('assembly','burger_kitchen'):del E['late_orders'] # Not part of their report; the closed-list check below covers it.
    if role not in('driver','assembly','burger_kitchen'):E['cancellations']=[(o['order_number'],bn(o),o['cancel_reason']) for o in new(cn)[:70]]
    if role in('manager','supervisor','customer_service'):E['low_ratings']=[(o['order_number'],o['rating']) for o in new([o for o in X if o['rating'] and o['rating']<=2])[:60]]
    if role in('manager','supervisor'):
        g=defaultdict(list)
        for o in has:g[o['_p']].append(o)
        named=lambda v:next((o['_name'].strip() for o in new(v) if (o['_name'] or '').strip()),'عميل')
        rep=[(k,v) for k,v in g.items() if any(first[k]!=o['id'] for o in v)];rep.sort(key=lambda x:(-len(x[1]),x[0]))
        E['customers']=[(named(v),'••••'+k[-4:],len(v)) for k,v in rep[:40]]
        E['invoice_review']=len([o for o in dn if not o['_rc'] or not (o['_ref'] or '').strip()][:100])
    if role in('manager','supervisor','driver'):
        E['drivers']={k:(len(v),sum(o['status']=='delivered' for o in v),sum(o['delivery_fee'] for o in v if o['status']=='delivered'),sum((val(o) for o in v if o['status']=='delivered'),D(0)),rnd(avg([dm(o) for o in v if o['status']=='delivered']),1),rnd(avg([D(o['rating']) for o in v if o['rating']]),2)) for k,v in grp(drv,[o for o in X if drv(o)]).items()}
        rr=[r for r in T['ff51_driver_ratings'] if f<=bday(r['rated_at'])<=t and r['_o']['branch_id'] in bs and (br is None or r['_o']['branch_id']==br) and (role!='driver' or r['driver_id']==me['id']) and (dv is None or r['driver_id']==dv) and flt(r['_o'])]
        g=defaultdict(list)
        for r in rr:g[r['driver_id']].append(D(r['stars']))
        E['internal_driver_ratings']={k:(len(v),rnd(avg(v),2),sum(x<=2 for x in v)) for k,v in g.items()}
        ss=[] if part else [s for s in T['ff42_driver_settlements'] if f<=s['settlement_date']<=t and s['branch_id'] in bs and (br is None or s['branch_id']==br) and (role!='driver' or s['driver_id']==me['id']) and (dv is None or s['driver_id']==dv)]
        cl=[s for s in ss if s['status']=='closed'];dfs=[s for s in ss if s['status']=='draft'];sm=lambda v:sum(v) if v else None
        E['finance_evidence']=dict(confirmed_received=sm([s['cash_received'] for s in cl]),confirmed_difference=sm([s['cash_due']-s['cash_received'] for s in cl]),draft_received=sm([s['cash_received'] for s in dfs]),closed_statements=len(cl),fee_collection_confirmed=sm([s['_f'] for s in cl if s['_f'] is not None]),fees_need_review=sum(s['_f'] is None for s in cl))
        at=defaultdict(D)
        if not part:
            for w in T['ff76_driver_work_sessions']:
                dd=next(d for d in DR if d['id']==w['driver_id'])
                if dd['branch_id'] not in bs or br and dd['branch_id']!=br or role=='driver' and dd is not me or dv and dd['id']!=dv:continue
                k=f
                while k<=t:
                    a=datetime(k.year,k.month,k.day,8,tzinfo=TZ);z=a+timedelta(hours=18);lo=max(a,w['checked_in_at']);hi=min(z,w['checked_out_at'])
                    if hi>lo:
                        n=hi-lo
                        for b in w['_b']:n-=max(timedelta(0),min(hi,b['ended_at'])-max(lo,b['started_at']))
                        at[(str(k),dd['id'])]+=D(int(n.total_seconds()))
                    k+=timedelta(1)
        E['attendance']={k:rnd(v/3600,2) for k,v in at.items()}
    if role in('manager','supervisor','driver'):
        g=defaultdict(list)
        for o in X:
            for x in o['_of']:
                if (role!='driver' or x['driver_id']==me['id']) and (dv is None or x['driver_id']==dv):g[x['driver_id']].append(x)
        E['dispatch_by_driver']={k:(len(v),)+tuple(sum(x['status']==z for x in v) for z in('accepted','rejected','expired'))+(rnd(avg([D((x['responded_at']-x['offered_at']).total_seconds()) for x in v]),1),) for k,v in g.items()}
        E['settlements']={}
        for s in ss:E['settlements'].setdefault(s['driver_id'],[]).append(s)
        E['settlements']={k:(len(v),sum(s['cash_due'] for s in v),sum(s['cash_received'] for s in v),sum(s['status']=='closed' for s in v),sum(s['status']=='draft' for s in v)) for k,v in E['settlements'].items()}
    tk=[o['_t'] for o in X if o['_t']]
    E['phase_times']=dict(assignment_minutes=rnd(avg([mins(o['created_at'],o['_t']['assigned_at']) for o in X if o['_t']]),1),pickup_minutes=rnd(avg([mins(x['assigned_at'],x['picked_up_at']) for x in tk if x['picked_up_at']]),1),travel_minutes=rnd(avg([mins(x['picked_up_at'],x['arrived_at']) for x in tk if x['arrived_at']]),1),handover_minutes=rnd(avg([mins(o['_t']['arrived_at'],o['_t']['delivered_at']) for o in dn]),1))
    E['delay_bands']=dict(green=sum(dm(o)<=30 for o in dn),yellow=sum(30<dm(o)<=60 for o in dn),red=len(late)+len(op))
    of=[x for o in X for x in o['_of'] if (role!='driver' or x['driver_id']==me['id']) and (dv is None or x['driver_id']==dv)]
    c=Counter(x['status'] for x in of);E['dispatch']=dict(offered=len(of),accepted=c['accepted'],rejected=c['rejected'],expired=c['expired'],three_minute=sum(x['expires_at']-x['offered_at']==timedelta(minutes=3) for x in of),ten_minute=sum(x['expires_at']-x['offered_at']==timedelta(minutes=10) for x in of))
    # An offer counts as confirmed only once a driver accepted it; a direct (cumulative) assignment counts at once.
    ev=[(o['id'],v,q) for o in X for v,q in o['_ev'] if (role!='driver' or v['driver_id']==me['id']) and (dv is None or v['driver_id']==dv)]
    sure=lambda mode:len({i for i,v,q in ev if v['mode']==mode and (v['kind']=='cumulative' or q and q['status']=='accepted')})
    E['assignment_review']=dict(manual_requests=sum(len(o['_man']) for o in X),assigned_without_manual_record=sum(bool(o['_t']) and not o['_man'] for o in X),special_direct_confirmed=len({i for i,v,q in ev if v['kind']=='cumulative' and v['mode']=='manual' and v['special']}),automatic_confirmed=sure('automatic'),manual_confirmed=sure('manual'),evidence_events=len(ev))
    aa=[a for o in X for a,_ in o['_adds']];iv=[a for a in aa if a['status']=='invoiced']
    E['additions']=dict(count=len(aa),invoiced_count=len(iv),invoiced_value=sum(a['amount'] for a in iv),avg_minutes=rnd(avg([mins(a['created_at'],a['invoiced_at']) for a in iv]),1))
    if role in('manager','supervisor','customer_service'):
        rs=[] if part or dv else [r for r in T['ff49_reservations'] if f<=bday(r['created_at'])<=t and r['branch_id'] in bs and (br is None or r['branch_id']==br) and (role!='customer_service' or r['created_by']==u)]
        c=Counter(r['status'] for r in rs);E['reservation_summary']=dict(total=len(rs),collected=c['collected'],cancelled=c['cancelled'],pending=c['new'])
        cs=[k for k in T['ff41_cases'] if f<=bday(k['created_at'])<=t and k['branch_id'] in bs and (br is None or k['branch_id']==br) and (role!='customer_service' or k['created_by']==u) and (dv is None or (k['_o']['_t'] or {}).get('driver_id')==dv) and flt(k['_o'])]
        E['complaints']=sorted(k['subject'] for k in cs)
        E['service_staff']={k:(len(v),sum(o['status']=='cancelled' for o in v),sum(o in late or o in op for o in v),rnd(avg([mins(o['created_at'],o['sent_at']) for o in v if o['sent_at']]),1)) for k,v in grp(lambda o:o['created_by'],X).items()}
    Y=lambda k:cnt([o for o in O if o['business_date']==k and seen(o)])
    wk=[Y(t-timedelta(i)) for i in range(1,8)]
    E['comparison']=dict(today=Y(t)[:2]+Y(t)[3:],yesterday=wk[0][:2]+wk[0][3:],last_week=wk[6][:2]+wk[6][3:],avg=(rnd(D(sum(w[0] for w in wk))/7,1),rnd(sum(w[3] for w in wk)/7,1)))
    return E
def norm(x):
    if isinstance(x,bool) or x is None:return x
    if isinstance(x,(int,float,D)):return D(str(x)).normalize()+0
    if isinstance(x,Half):return Half(norm(i) for i in x)
    if isinstance(x,(list,tuple)):return [norm(i) for i in x]
    if isinstance(x,dict):return {str(k):norm(v) for k,v in x.items()}
    return x
def actual(r,E):
    A={};g=lambda k,key,*f:{(key(x) if callable(key) else x[key]):tuple(x[i] for i in f) for x in r[k]}
    A['totals']={k:r['totals'].get(k) for k in E['totals']}
    A['days']=g('days','work_day','orders','delivered','cancelled','net');A['branch_rows']=g('branch_rows','branch_id','orders','delivered','cancelled','net')
    A['hourly']={x['hour_of_day']:x['orders'] for x in r['hourly']};A['areas']=g('areas','area_name','orders','delivered','new_customers');A['items']=g('items','item_name','quantity','revenue')
    A['drivers']=g('drivers','driver_id','assigned','delivered','delivery_fees_due','invoice_value','average_minutes','average_rating');A['internal_driver_ratings']=g('internal_driver_ratings','driver_id','ratings','average_stars','low_ratings')
    A['finance_evidence']={k:v for k,v in r['finance_evidence'].items() if k!='basis'};A['attendance']={(x['report_day'],x['driver_id']):x['work_hours'] for x in r['attendance']}
    lst=lambda k,*f:[tuple(x[i] for i in f) for x in r[k]]
    A['offer_performance']=g('offer_performance','offer_name','orders','quantity','registered_value');A['free_delivery_orders']=lst('free_delivery_orders','order_number','branch_name','total_amount')
    A['late_orders']=[(x['order_number'],x['status'],x['delivery_minutes'] if x['status']=='delivered' else None) for x in sorted(r['late_orders'],key=lambda x:x['order_number'])]
    A['cancellations']=lst('cancellations','order_number','branch_name','reason');A['low_ratings']=lst('low_ratings','order_number','rating');A['customers']=lst('customers','customer_name','phone_masked','orders');A['invoice_review']=len(r['invoice_review'])
    A['dispatch_by_driver']=g('dispatch_by_driver','driver_id','offered','accepted','rejected','expired','avg_response_seconds');A['settlements']=g('settlements','driver_id','statements','cash_due','cash_received','closed_statements','draft_statements')
    for k in('phase_times','delay_bands','dispatch','assignment_review','additions','reservation_summary'):A[k]=r.get(k)
    A['complaints']=sorted(x['subject'] for x in r['complaints']);A['service_staff']=g('service_staff','staff_id','orders','cancelled','late','average_process_minutes')
    c=r['comparison'];z=lambda d:(d.get('orders',0),d.get('delivered',0),d.get('net',0));A['comparison']=dict(today=z(c['today']),yesterday=z(c['yesterday']),last_week=z(c['last_week']),avg=(c['previous_week_average']['orders'],c['previous_week_average']['net']))
    return {k:A[k] for k in E}
bad=Counter();n=0;shown=Counter()
cases=[(M,'manager',{}),(M,'manager',{'br':B[0]['id']}),(M,'manager',{'dv':DR[0]['id']}),(M,'manager',{'item':'cola'}),(M,'manager',{'area':'HADDA'}),(M,'manager',{'status':'pending'}),(M,'manager',{'status':'cancelled'}),(M,'manager',{'staff':CS[0]}),(SUP,'supervisor',{}),(SUP2,'supervisor',{}),(SUP2,'supervisor',{'br':B[1]['id'],'item':'برجر'}),(SUP,'supervisor',{'dv':DR[0]['id']}),(CS[1],'customer_service',{}),(CA[2],'cashier',{})]+[(u,'driver',{}) for u in list(DU)[:3]]+[(ASM,'assembly',{}),(ASM,'assembly',{'item':'برجر'}),(ASM,'assembly',{'status':'cancelled'}),(KIT[0],'burger_kitchen',{}),(KIT[1],'burger_kitchen',{'item':'cola'})]
for u,role,kw in cases:
    for f,t in [(date(2020,3,2),date(2020,3,2)),(date(2020,3,4),date(2020,3,10)),(date(2020,2,29),date(2020,3,12))]:
        a=[f"'{f}'",f"'{t}'"]+["null" if kw.get(k) is None else "'"+kw[k]+"'" for k in('br','dv','staff','area','item','status')]
        r=json.loads(psql(f"begin;select set_config('request.jwt.claim.sub','{u}',true) where false;set local request.jwt.claim.sub='{u}';select ff_private.a10_report_core({','.join(a)});rollback;"),parse_float=D)
        E=expect(u,role,f,t,**kw);A=actual(r,E)
        for k in E:
            n+=1;e,c=norm(E[k]),norm(A[k])
            if not same(e,c):
                bad[k]+=1
                if shown[k]<2:
                    shown[k]+=1
                    dif={i:(e.get(i),c.get(i)) for i in set(e)|set(c) if not same(e.get(i),c.get(i))} if isinstance(e,dict) else (e,c)
                    print('DIFF',k,role,list(kw),f,t,'expected/actual',str(dif)[:400])
# What an assembly or kitchen account must not receive from the function the page calls, and requests that must be refused.
call=lambda u,br='null':f"begin;set local request.jwt.claim.sub='{u}';select public.ff_a10_reporting_center('2020-02-29','2020-03-12',{br},null,null,null,null,null);"
for u in (ASM,KIT[0]):
    r=json.loads(psql(call(u)))
    for k in('late_orders','cancellations','customers','low_ratings','internal_low_ratings','invoice_review','drivers','settlements','service_staff','complaints','staff_grievances','grievances','attendance','finance_evidence','dispatch_by_driver','approval'):
        n+=1
        if r.get(k):bad['closed '+k]+=1
    for k in('net','item_sales','delivery_fees','average_order','rating_avg','new_customers'):
        n+=1
        if k in r['totals']:bad['closed total '+k]+=1
    print(r['role'],'orders',r['totals']['orders'],'sections',r['available_sections'])
def refused(name,sql):
    global n
    n+=1;p=subprocess.run(PSQL+['-v','ON_ERROR_STOP=1','-qAt','-v','VERBOSITY=sqlstate'],input=sql+';rollback;',text=True,capture_output=True)
    if '42501' not in p.stderr:bad['not refused: '+name]+=1
refused('assembly, other branch',call(ASM,"'"+B[1]['id']+"'"));refused('kitchen, other branch',call(KIT[0],"'"+B[1]['id']+"'"))
refused('assembly, access switched off','begin;update public.ff_v9_assembly_access set enabled=false;'+call(ASM)[6:])
refused('kitchen, two branches',f"begin;insert into public.ff_user_branches(user_id,branch_id) values('{KIT[0]}','{B[1]['id']}');"+call(KIT[0])[6:])
print('sections compared',n,'differences',dict(bad));sys.exit(bool(bad))
