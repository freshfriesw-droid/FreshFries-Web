from pathlib import Path
import ast,re,base64,json,copy,datetime,os,shutil,csv,io
from playwright.sync_api import sync_playwright
root=Path(os.environ.get('FF_QA_ROOT',Path(__file__).resolve().parents[1])); wr=Path(os.environ.get('FF_QA_OUTPUT',root/'ff360-center-evidence'));wr.mkdir(parents=True,exist_ok=True); source=Path(os.environ.get('FF_QA_INDEX',root/'index.html'))
fixture=next(ast.literal_eval(n.value) for n in ast.parse((root/'scripts/a06-navigation-qa.py').read_text()).body if isinstance(n,ast.Assign) and any(isinstance(t,ast.Name) and t.id=='fixture' for t in n.targets))
# Keep periodic A08 refreshes coherent with explicitly seeded offline fixtures.
# The shared navigation fixture otherwise returns a legacy envelope without ff360_center.
# Do not disable production refreshes or loosen the freshness/scope checks.
rpc_anchor="if(name==='ff80_dashboard_metrics')return {role,business_day:'2026-11-25',orders_today:1,late_today:0,completed_today:0,available_drivers:0};"
assert fixture.count(rpc_anchor)==1
fixture=fixture.replace("window.__a06Calls=[];","window.__a06Calls=[];window.__qaCenterReply=null;",1)
fixture=fixture.replace(rpc_anchor,"""if(name==='ff80_dashboard_metrics'){
  const reply=window.__qaCenterReply;
  if(role==='manager'&&data?.role==='manager'&&reply){
   if(reply.mode!=='valid'||(args.p_branch||null)!==reply.branch)throw Error('QA A08 unavailable for scope');
   return {role,business_day:'2026-12-03',ff360_center:JSON.parse(JSON.stringify(reply.value))};
  }
  return {role,business_day:'2026-11-25',orders_today:1,late_today:0,completed_today:0,available_drivers:0};
 }""",1)
# Pin the actual tested HTML; external SDK/network deliberately blocked.
def inline_host():
 h=source.read_text(); deferred=[]
 def script(m):
  src=m.group(1)
  if src.startswith('http'):return '<!-- external SDK omitted -->'
  b=(root/src.split('?')[0]).read_text();assert not re.search(r'</script',b,re.I);deferred.append('<script>\n'+b+'\n</script>');return '<!-- deferred -->'
 h=re.sub(r'<script[^>]*\bsrc="([^"]+)"[^>]*>\s*</script>',script,h,flags=re.I)
 def link(m):
  tag=m.group(0);src=m.group(1)
  if 'rel="stylesheet"' in tag:return '<style>'+ (root/src.split('?')[0]).read_text()+'</style>'
  return '<!-- offline link -->'
 h=re.sub(r'<link[^>]*\bhref="([^"]+)"[^>]*>',link,h,flags=re.I)
 h=h.replace('</body>','\n'.join(deferred)+'\n</body>');h=h.replace('./assets/ff-official-logo.png','data:image/png;base64,'+base64.b64encode((root/'assets/ff-official-logo.png').read_bytes()).decode())
 stub="""<script>(()=>{for(const k of ['localStorage','sessionStorage']){const m=new Map();Object.defineProperty(window,k,{configurable:true,value:{getItem:x=>m.has(String(x))?m.get(String(x)):null,setItem:(x,v)=>m.set(String(x),String(v)),removeItem:x=>m.delete(String(x)),clear:()=>m.clear(),key:i=>[...m.keys()][i]??null,get length(){return m.size}}});}})();</script>"""
 return h.replace('<head>','<head>'+stub,1)
keys=['orders_today','late_today','completed_today','available_drivers']
mods=['knowledge','operations','sales','cashboxes','accounting','inventory','human_resources','digital_menu','digital_management','governance','integration','reports']
ints=['google_business','digital_menu','whatsapp_business','meta_social','github','canva','windsor','google_maps','google_analytics_search','google_workspace','google_cloud_services','telegram']
def envelope(branch=None):
 codes=['cairo','khamseen','sam_mall'] if branch is None else [{'b1':'cairo','b2':'sam_mall','b3':'khamseen'}[branch]]
 branches=[dict(branch_code=c,metrics=dict(zip(keys,[3,1,2,1] if c=='cairo' else [0,0,0,0]))) for c in codes]
 start=datetime.date(2026,11,28); audit=dict(source='ff_audit_log',timezone='Asia/Aden',scope='operating_branches_only',start=start.isoformat(),end=(start+datetime.timedelta(days=6)).isoformat(),days=[dict(calendar_date=(start+datetime.timedelta(days=i)).isoformat(),event_count=i) for i in range(7)]); health=dict(status='healthy',source_at='2026-12-03T23:00:00Z',checked_at='2026-12-03T23:05:00Z',option_count=30,sku_count=26,updated_items=0,unmapped_offers=0,job_active=True,consistency=dict(consistent=True,snapshot_valid=True,mapping_valid=True,price_drift=0,availability_drift=0,category_drift=0,unmapped_active_items=6))
 invoice=dict(source='ff360_invoice_reference_events',scope='operating_branches_only',timezone='Asia/Aden',start=start.isoformat(),end=(start+datetime.timedelta(days=6)).isoformat(),branch_id=branch,events=5 if branch is None else 0,with_reference=4 if branch is None else 0,without_reference=1 if branch is None else 0,reference_groups=2 if branch is None else 0,cross_order_review=1 if branch is None else 0,unlinked_ticket_review=0,same_order_reuse=1 if branch is None else 0,mode='reference_review_not_financial_totals')
 finance=dict(schema_version=1,mode='development_only',scope='operating_branches_only',branch_id=branch,as_of='2026-12-03T23:00:00Z',gate_enabled=False,commercial_activation=False,desks=4 if branch is None else (2 if branch=='b1' else 1),assigned_desks=3 if branch is None else (0 if branch=='b3' else (2 if branch=='b1' else 1)),drafts=3 if branch is None else 0,local_drafts=1 if branch is None else 0,delivery_drafts=1 if branch is None else 0,reservation_drafts=1 if branch is None else 0,opening_proposals=1 if branch is None else 0,shifts=1 if branch is None else 0,open_shifts=0,closed_shifts=1 if branch is None else 0,invoices=2 if branch is None else 0,collections=3 if branch is None else 0,refunds=1 if branch is None else 0,closings=1 if branch is None else 0,voucher_receipts=1 if branch is None else 0,voucher_disbursements=2 if branch is None else 0,voucher_posted=1 if branch is None else 0,voucher_unposted=1 if branch is None else 0,voucher_reversed=1 if branch is None else 0)
 finance['pos_journal_review']=dict(source='ff360_pos_journal_review',mode='development_reconciliation_only',events=6 if branch is None else 0,unposted=2 if branch is None else 0,posted=2 if branch is None else 0,reversed=1 if branch is None else 0,review_required=1 if branch is None else 0)
 inst=dict(schema_version=1,mode='development_readiness_only',scope='operating_branches_plus_central_when_global',branch_id=branch,as_of='2026-12-03T23:00:00Z',commercial_activation=False,accounting=dict(gate_enabled=False,accounts=4 if branch is None else None,entries=2,sealed_entries=2,lines=4),inventory=dict(gate_enabled=False,materials=5 if branch is None else None,warehouses=4 if branch is None else 1,movements=3,balance_rows=2,drifts=0,dispatches=2,in_transit=1,confirmed_transfers=1),purchases=dict(supplier_refs=2 if branch is None else None,verified_supplier_refs=1 if branch is None else None,orders=1,lines=1,receipts=2,matched_invoices=1,matched_receipts=2),hr=dict(scope='global_identity_review_only',candidates=9,verified=0,pending=9,profile_candidates=4,staff_candidates=6) if branch is None else None)
 inst['hr_day_review']=dict(source='ff360_hr_day_review_rollup',mode='development_day_review_only',branch_id=branch,review_records=5 if branch is None else 3 if branch=='b1' else 0,current_days=4 if branch is None else 2 if branch=='b1' else 0,superseded_records=1 if branch in [None,'b1'] else 0,present_review=1 if branch in [None,'b1'] else 0,absence_review=1 if branch is None else 0,leave_review=1 if branch in [None,'b1'] else 0,rest_day_review=1 if branch is None else 0)
 inst['inventory_limit_review']=dict(source='ff360_inventory_limit_review',mode='development_limit_review_only',branch_id=branch,pairs=6 if branch is None else 3 if branch=='b1' else 0,configured=5 if branch is None else 2 if branch=='b1' else 0,not_configured=1 if branch in [None,'b1'] else 0,opening_required=1 if branch is None else 0,below_minimum=1 if branch in [None,'b1'] else 0,above_maximum=1 if branch is None else 0,within_limits=1 if branch in [None,'b1'] else 0,review_required=1 if branch is None else 0)
 inst['inventory_count_review']=dict(source='ff360_inventory_count_review',mode='development_observations_only',branch_id=branch,observations=3 if branch is None else 2 if branch=='b1' else 0,matched=2 if branch is None else 1 if branch=='b1' else 0,variance_observed=1 if branch in [None,'b1'] else 0,same_book_revision=2 if branch is None else 1 if branch=='b1' else 0,changed_book_revision=1 if branch in [None,'b1'] else 0)
 inst['material_reference_preview']=dict(source_at='2026-12-04T06:47:29Z',source_hash='a'*64,snapshot=dict(schema_version=1,source='Fresh Fries Knowledge Hub',mode='reference_preview_only',total=4,approved=2,pending=1,excluded=1,cards=[dict(code='FF-MAT-001',name='QA fixed material',base_unit='كيلوجرام',dimension='وزن',decision=105,source_version=587,source_record=227,units=[dict(unit='شوال',factor=20,mode='fixed',weight_basis=None)]),dict(code='FF-MAT-008',name='QA measured material',base_unit='حبة',dimension='عدد',decision=101,source_version=580,source_record=234,units=[dict(unit='كرتون',factor=None,mode='measured_count',weight_basis=None)])])) if branch is None else None
 refrow=lambda n:dict(status='healthy',content_integrity='matched',revision=14,requested_revision=14,source_count=n,local_count=n,revision_mismatches=0,last_success_at='2026-12-03T22:57:00Z',checked_at='2026-12-03T22:57:00Z')
 refsync=dict(schema_version=1,source='ff360_reference_sync_health',scope='global_reference_sync_only',mode='existing_read_only',branch_id=None,as_of='2026-12-03T23:00:00Z',window_start='2026-12-02T23:00:00Z',job_active=True,latest_worker_status='success',attempts=dict(total=4,success=3,failed=1,expired=0,queued=0,claimed=0),supplier=refrow(12),employee=refrow(32)) if branch is None else None
 period=dict(schema_version=1,source='ff360_gl_period_movements_dev',mode='development_period_movements_only',branch_id=branch,start='2026-11-27',end='2026-12-03',timezone='Asia/Aden',as_of='2026-12-03T23:00:00Z',commercial_activation=False,opening_balances_included=False,entries=1 if branch in [None,'b1'] else 0,valid_entries=1 if branch in [None,'b1'] else 0,review_required=0,reversal_entries=0,status='verified_period_movements' if branch in [None,'b1'] else 'no_movements',row_count=2 if branch in [None,'b1'] else 0,details_status='complete' if branch in [None,'b1'] else 'not_available',totals=dict(snapshot_groups=2,accounts=2,lines=2,debit='9007199254740993.01',credit='9007199254740993.01',net_debit='9007199254740993.01',net_credit='9007199254740993.01') if branch in [None,'b1'] else None,rows=[dict(account_id='00000000-0000-4000-8000-000000000021',account_code_snapshot='QA-A',account_name_snapshot='QA asset',line_count=1,debit='9007199254740993.01',credit='0.00',net_debit='9007199254740993.01',net_credit='0.00'),dict(account_id='00000000-0000-4000-8000-000000000022',account_code_snapshot='QA-B',account_name_snapshot='=QA formula',line_count=1,debit='0.00',credit='9007199254740993.01',net_debit='0.00',net_credit='9007199254740993.01')] if branch in [None,'b1'] else [])
 receipt=dict(technical_number='DEV-00000000-0000-4000-8000-000000000021',branch_id='b1',branch_code='cairo',channel='delivery',issued_at='2026-12-03T22:45:00Z',lines=[dict(name='QA item <img src=x>',quantity=2,unit_price='12.25',line_total='24.50')],items_subtotal='24.50',delivery_fee='3',total='27.50',collected='15.25',refunded='2.25',net_collected='13',uncollected_before_refunds='12.25',methods=dict(cash=dict(collected='10',refunded='2'),wallet=dict(collected='5.25',refunded='0.25'),bank=dict(collected='0',refunded='0')))
 receipt_review=dict(schema_version=1,source='ff360_pos_recent_receipts',mode='development_receipt_preview_only',branch_id=branch,business_day='2026-12-03',as_of='2026-12-03T23:00:00Z',commercial_activation=False,limit=5,total_count=1 if branch is None else 0,status='available' if branch is None else 'no_receipts',receipts=[receipt] if branch is None else [])
 return dict(audit=audit,menu_sync=health,reference_sync_health=refsync,gl_period_review=period,pos_receipt_review=receipt_review,invoice_reference_review=invoice,financial_development=finance,institutional_development=inst,schema_version=1,source='A08',environment='development',timezone='Asia/Aden',mode='existing_read_only',business_day='2026-12-03',as_of='2026-12-03T23:00:00Z',branch_id=branch,branch_count=len(codes),branches=branches,totals={k:sum(b['metrics'][k] for b in branches) for k in keys},cards=[dict(metric_key=k,title_ar='مؤشر '+k,definition_ar='تعريف '+k,period_key='live' if k=='available_drivers' else 'business_day',definition_version=1) for k in keys],modules=[dict(module_key=k,title_ar=k,can_open=False) for k in mods],integrations=[dict(destination_key=k,title_ar=k,eligibility='approval_required' if k=='whatsapp_business' else 'verify_existing',gate_key='F1-OAUTH',can_open=False) for k in ints])
checks=[]
def ck(label,v):
 checks.append((label,bool(v)));print('PASS' if v else 'FAIL',label,flush=True);assert v,label
# Existing A08 cache lives inside a closure. Inject test-only hooks into the in-memory document, never production source.
host=inline_host();anchor="let dailyKpi={key:'',request:0,last:0,pending:false,values:null,error:false};"
assert host.count(anchor)==1
host=host.replace(anchor,anchor+"""window.__qaCenterSet=(v,branch,mode='valid')=>{window.__qaCenterReply={value:v,branch:branch||null,mode};document.getElementById('ffx-branch').value=branch||'';ensureDailyKpi();dailyKpi.request++;dailyKpi.pending=false;dailyKpi.last=Date.now()-(mode==='stale'?100000:0);dailyKpi.error=mode==='error';dailyKpi.values={role:'manager',business_day:'2026-12-03',ff360_center:v};if(mode==='wrongkey')dailyKpi.key='previous-actor';window.dispatchEvent(new Event('ff360-a08-updated'));};""")
with sync_playwright() as pw:
 b=pw.chromium.launch(**({'executable_path':shutil.which('chromium')} if shutil.which('chromium') else {'channel':'chrome'}),headless=True,args=['--no-sandbox']);
 for w in [390,1280]:
  c=b.new_context(viewport={'width':w,'height':850},service_workers='block',reduced_motion='reduce');c.route('**/*',lambda r:r.continue_() if r.request.url.startswith('data:') else r.abort());p=c.new_page();p.set_default_timeout(3500);errs=[];p.on('pageerror',lambda e:errs.append(str(e)));p.set_content(host,wait_until='load',timeout=15000);p.evaluate(fixture,'manager');p.evaluate("()=>window.dispatchEvent(new Event('ff-assembly-snapshot-success'))");p.wait_for_timeout(250)
  home=p.locator('#ff360-primary');vals=home.locator('[data-ff360-live-metric] .ff360-value');
  ck(f'{w} manager home four cards and 12 modules',home.is_visible() and vals.count()==4 and home.locator('[data-module]').count()==12)
  ck(f'{w} no envelope means unknown not zero',vals.all_text_contents()==['—']*4)
  def setval(v,branch=None,mode='valid'):
   p.evaluate('([v,b,m])=>__qaCenterSet(v,b,m)',[v,branch,mode]);p.wait_for_timeout(100)
  setval(envelope());ck(f'{w} global totals rendered',vals.all_text_contents()==['3','1','2','1']);ck(f'{w} real source labels and date','A08' in home.locator('[data-ff360-live-status]').inner_text() and '2026-12-03' in home.locator('[data-ff360-live-status]').inner_text());ck(f'{w} definition tooltip',home.locator('[data-ff360-live-metric=late_today]').get_attribute('title')=='تعريف late_today')
  before=p.evaluate("()=>__a06Calls.filter(x=>x.name==='ff80_dashboard_metrics').length")
  home.get_by_role('button',name='تحديث المؤشرات',exact=True).click()
  p.wait_for_function("n=>__a06Calls.filter(x=>x.name==='ff80_dashboard_metrics').length>n",arg=before)
  ck(f'{w} actual refresh retains scoped fixture',vals.all_text_contents()==['3','1','2','1'])
  p.evaluate("()=>{__qaCenterReply.mode='error'}")
  home.get_by_role('button',name='تحديث المؤشرات',exact=True).click()
  p.wait_for_function("()=>[...document.querySelectorAll('[data-ff360-live-metric] .ff360-value')].every(x=>x.textContent==='—')")
  ck(f'{w} actual failed refresh hides prior fixture',vals.all_text_contents()==['—']*4)
  setval(envelope())
  setval(envelope('b2'),'b2');ck(f'{w} branch true zero distinct from missing',vals.all_text_contents()==['0']*4)
  setval(envelope(),'b2');ck(f'{w} mismatched branch hidden',vals.all_text_contents()==['—']*4)
  bad=envelope();bad['totals']['orders_today']=99;setval(bad);ck(f'{w} mismatched total rejected',vals.all_text_contents()==['—']*4)
  bad=envelope();bad['branches'][0]['branch_code']='qa';setval(bad);ck(f'{w} QA branch rejected',vals.all_text_contents()==['—']*4)
  setval(envelope(),None,'stale');ck(f'{w} stale cache rejected',vals.all_text_contents()==['—']*4)
  setval(envelope(),None,'error');ck(f'{w} failed refresh hides cached values',vals.all_text_contents()==['—']*4)
  setval(envelope(),None,'wrongkey');ck(f'{w} previous account scope rejected',vals.all_text_contents()==['—']*4)
  setval(envelope());search=home.locator('input[type=search]');search.fill('التقارير');p.wait_for_timeout(100);ck(f'{w} search retains text across refresh',search.input_value()=='التقارير' and home.locator('[data-module=reports]').is_visible());search.fill('١٢٣');p.wait_for_timeout(100);ck(f'{w} scoped order search in Arabic digits',home.locator('[data-ff360-order-result="123"]').count()==1);setval(envelope('b2'),'b2');ck(f'{w} other branch order hidden',home.locator('[data-ff360-order-result]').count()==0);setval(envelope());ck(f'{w} order returns for authorized scope',home.locator('[data-ff360-order-result="123"]').count()==1);setval(envelope(),None,'stale');ck(f'{w} stale session removes order search results',home.locator('[data-ff360-order-result]').count()==0);setval(envelope());search.fill('123');home.locator('[data-ff360-order-result="123"]').click();p.wait_for_timeout(150);ck(f'{w} existing authorized order route',p.locator('#orderSearch').input_value()=='123' and p.locator('#staffOrders').is_visible());p.locator('#ff360-home-button').click();p.wait_for_timeout(100);setval(envelope());
  home.locator('[data-module=integration]').click();p.wait_for_timeout(1100);setval(envelope());ck(f'{w} 12 live eligibility cards',home.locator('[data-ff360-destination]').count()==12 and 'يتطلب اعتمادًا محددًا' in home.locator('[data-ff360-destination=whatsapp_business]').inner_text());ck(f'{w} no misleading connected badge','ليست إثبات اتصال' in home.inner_text());ck(f'{w} audit seven days',home.locator('[data-ff360-audit] tbody tr').count()==7);ck(f'{w} sync health shows mapped scope','26 رمزًا / 30 خيارًا' in home.locator('[data-ff360-sync-health]').inner_text());ck(f'{w} verified catalog counts and legacy separate','فروق السعر: 0' in home.locator('[data-ff360-sync-health]').inner_text() and 'أصناف تشغيلية خارج الربط: 6' in home.locator('[data-ff360-sync-health]').inner_text());bad=envelope();bad['menu_sync']['consistency'].update(consistent=False,price_drift=1);setval(bad);ck(f'{w} contradictory healthy status rejected','غير متاحة' in home.locator('[data-ff360-sync-health]').inner_text());bad['menu_sync']['status']='failed';setval(bad);ck(f'{w} failed status shows observed drift','فروق السعر: 1' in home.locator('[data-ff360-sync-health]').inner_text());bad=envelope();bad['menu_sync']['consistency']=dict(consistent=False,snapshot_valid=False);bad['menu_sync']['status']='failed';setval(bad);ck(f'{w} corrupt snapshot status shown','بصمة النسخة المرجعية غير متحققة' in home.locator('[data-ff360-sync-health]').inner_text());bad=envelope();bad['menu_sync'].pop('consistency');setval(bad);ck(f'{w} missing consistency cannot appear healthy','غير متاحة' in home.locator('[data-ff360-sync-health]').inner_text());bad=envelope();bad['audit']['days'][0]['event_count']=-1;bad['menu_sync']['status']='invented';setval(bad);ck(f'{w} invalid auxiliary results hidden',home.locator('[data-ff360-audit] tbody tr').count()==0 and 'غير متاحة' in home.locator('[data-ff360-sync-health]').inner_text());
  setval(envelope());rs=home.locator('[data-ff360-reference-sync]');rc=rs.locator('[data-ff360-reference-sync-count]');st=rs.locator('[data-ff360-reference-sync-status]')
  ck(f'{w} reference sync health uses actual envelope counts',rc.count()==16 and rs.locator('[data-ff360-reference-sync-count=supplier\\.local_count]').inner_text()=='12' and rs.locator('[data-ff360-reference-sync-count=employee\\.local_count]').inner_text()=='32' and st.all_text_contents()==['مطابقة الأعداد والنسخ حديثة']*2)
  bad=envelope();bad['reference_sync_health']['supplier']['local_count']=11;setval(bad);ck(f'{w} contradictory healthy reference sync hidden',rc.count()==0 and 'غير متاحة' in rs.inner_text())
  bad['reference_sync_health']['supplier']['status']='inconsistent';setval(bad);ck(f'{w} reference mismatch correctly displayed',st.first.inner_text()=='اختلاف محلي يحتاج مراجعة')
  ci=rs.locator('[data-ff360-reference-content-integrity]');setval(envelope());ck(f'{w} local content verified independently',ci.all_text_contents()==['المحتوى المحلي مطابق للقطة المقبولة']*2)
  bad=envelope();bad['reference_sync_health']['supplier']['content_integrity']='inconsistent';setval(bad);ck(f'{w} contradictory healthy content drift rejected',rc.count()==0)
  bad['reference_sync_health']['supplier']['status']='inconsistent';setval(bad);ck(f'{w} content mismatch shown even when counts and revisions match',rc.count()==16 and ci.first.inner_text()=='اختلاف محتوى محلي يحتاج مراجعة' and st.first.inner_text()=='اختلاف محلي يحتاج مراجعة')
  bad=envelope();bad['reference_sync_health']['employee']['content_integrity']='unavailable';bad['reference_sync_health']['employee']['status']='unavailable';setval(bad);ck(f'{w} unavailable content check is not healthy',ci.last.inner_text()=='تعذر التحقق من المحتوى المحلي')
  bad=envelope();del bad['reference_sync_health']['employee']['content_integrity'];setval(bad);ck(f'{w} missing integrity contract fails closed',rc.count()==0 and ci.count()==0)
  bad=envelope();bad['reference_sync_health']['supplier']['requested_revision']=15;bad['reference_sync_health']['employee']['requested_revision']=15;bad['reference_sync_health']['supplier']['status']='pending_revision';bad['reference_sync_health']['employee']['status']='pending_revision';setval(bad);ck(f'{w} pending revision shown independently',st.all_text_contents()==['نسخة مطلوبة لم تصل بعد']*2)
  bad=envelope();bad['reference_sync_health']['latest_worker_status']='failed';bad['reference_sync_health']['supplier']['status']='failed';bad['reference_sync_health']['employee']['status']='failed';setval(bad);ck(f'{w} failed shared worker shown',st.all_text_contents()==['فشل أو انتهاء آخر محاولة']*2)
  bad=envelope();bad['reference_sync_health']['employee']['last_success_at']='2026-12-03T22:00:00Z';bad['reference_sync_health']['employee']['status']='stale';setval(bad);ck(f'{w} stale employee snapshot distinct from fresh supplier',st.last.inner_text()=='آخر تحقق قديم' and st.first.inner_text()=='مطابقة الأعداد والنسخ حديثة')
  bad=envelope();bad['reference_sync_health']['attempts']['total']=999;setval(bad);ck(f'{w} impossible attempt partition hidden',rc.count()==0)
  bad=envelope('b1');bad['reference_sync_health']=envelope()['reference_sync_health'];setval(bad,'b1');ck(f'{w} global reference counts withheld from branch scope even if supplied',rc.count()==0 and st.count()==0);ck(f'{w} branch reference notice states global only','للنطاق العام فقط' in rs.inner_text())
  setval(envelope());ck(f'{w} reference health no overflow',rc.count()==16 and p.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
  p.locator('#ff360-home-button').click();p.wait_for_timeout(100);setval(envelope());ck(f'{w} back home values preserved',vals.all_text_contents()==['3','1','2','1']);ck(f'{w} no overflow',p.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
  home.locator('[data-module=sales]').click();p.wait_for_timeout(150);setval(envelope());inv=home.locator('[data-ff360-invoice-review]');iv=inv.locator('[data-ff360-invoice-count]');
  ck(f'{w} reference review shows real fixture counts',iv.count()==7 and inv.locator('[data-ff360-invoice-count=events]').inner_text()=='5' and inv.locator('[data-ff360-invoice-count=cross_order_review]').inner_text()=='1')
  ck(f'{w} no financial claim','لا تمثل فواتير فريدة أو مبالغ محصلة أو إيرادات' in inv.inner_text())
  setval(envelope('b2'),'b2');ck(f'{w} scoped zero is distinct from unavailable',inv.locator('[data-ff360-invoice-count=events]').inner_text()=='0')
  bad=envelope('b2');bad['invoice_reference_review']['branch_id']='b1';setval(bad,'b2');ck(f'{w} mismatched reference-review scope rejected',iv.count()==0 and 'غير متاحة' in inv.inner_text())
  bad=envelope();bad['invoice_reference_review']['without_reference']=99;setval(bad);ck(f'{w} contradictory reference-review counts rejected',iv.count()==0)
  bad=envelope();bad.pop('invoice_reference_review');setval(bad);ck(f'{w} missing reference-review is not zero',iv.count()==0)
  setval(envelope());ck(f'{w} sales reference review no overflow',p.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
  setval(envelope(),None,'stale');ck(f'{w} stale reference review rejected',iv.count()==0)
  setval(envelope());
  fdev=home.locator('[data-ff360-financial-dev]');fc=fdev.locator('[data-ff360-financial-count]');
  ck(f'{w} sales development status distinct from real revenue',fc.count()==7 and fdev.locator('[data-ff360-financial-count=drafts]').inner_text()=='3' and 'لا تشغيل تجاري' in fdev.inner_text())
  pr=fdev.locator('[data-ff360-receipt-review]');receipt=pr.locator('[data-ff360-receipt-number]');btn=pr.locator('[data-ff360-receipt-print-width="58"]')
  ck(f'{w} saved development receipt shown separately',receipt.count()==1 and pr.locator('[data-ff360-receipt-print-width]').count()==2)
  receipt.locator('summary').click()
  ck(f'{w} exact receipt line and separate refund and net',receipt.locator('tbody tr').count()==1 and receipt.locator('[data-ff360-receipt-amount=net_collected]').inner_text()=='13 ر.ي' and receipt.locator('[data-ff360-receipt-amount=refunded]').inner_text()=='2.25 ر.ي' and receipt.locator('[data-ff360-receipt-amount=uncollected_before_refunds]').inner_text()=='12.25 ر.ي' and 'غير تجارية' in receipt.inner_text())
  ck(f'{w} receipt item rendered as literal text',receipt.locator('td').first.inner_text()=='QA item <img src=x>' and receipt.locator('img').count()==0)
  p.evaluate("""()=>{window.__receiptPrintCalls=[];const old=Object.getOwnPropertyDescriptor(HTMLIFrameElement.prototype,'contentWindow');Object.defineProperty(HTMLIFrameElement.prototype,'contentWindow',{...old,get(){const w=old.get.call(this);if(this.dataset.ff360ReceiptPrint){const f=this;w.focus=()=>{};w.print=()=>{__receiptPrintCalls.push({width:f.dataset.ff360ReceiptPrint,text:w.document.body.innerText,css:w.document.head.innerText,style:w.document.querySelector('style')?.textContent,images:w.document.querySelectorAll('img').length});w.dispatchEvent(new Event('afterprint'));};}return w;}});window.__oldReceiptButton=document.querySelector('[data-ff360-receipt-print-width="58"]');}""")
  btn.click()
  ck(f'{w} 58mm browser print uses exact redacted snapshot',p.evaluate("""()=>__receiptPrintCalls.length===1&&__receiptPrintCalls[0].width==='58'&&__receiptPrintCalls[0].text.includes('27.50 ر.ي')&&__receiptPrintCalls[0].text.includes('غير تجارية')&&__receiptPrintCalls[0].style.includes('width:54mm')&&__receiptPrintCalls[0].images===0&&!document.querySelector('[data-ff360-receipt-print]')"""))
  pr.locator('[data-ff360-receipt-print-width="80"]').click();ck(f'{w} 80mm browser print layout and cleanup',p.evaluate("()=>__receiptPrintCalls.length===2&&__receiptPrintCalls[1].style.includes('width:76mm')&&!document.querySelector('[data-ff360-receipt-print]')"))
  bad=envelope();bad['pos_receipt_review']['receipts'][0]['lines'][0]['line_total']='24.51';setval(bad);ck(f'{w} receipt line penny mismatch blocks print',receipt.count()==0 and btn.count()==0)
  bad=envelope();bad['pos_receipt_review']['receipts'][0]['methods']['cash']['refunded']='11';setval(bad);ck(f'{w} excessive refund blocks receipt',receipt.count()==0)
  bad=envelope('b2');bad['pos_receipt_review']=envelope()['pos_receipt_review'];setval(bad,'b2');ck(f'{w} global receipt hidden in branch scope',receipt.count()==0 and btn.count()==0)
  p.evaluate("()=>__oldReceiptButton.click()");ck(f'{w} detached stale receipt button cannot print',p.evaluate("()=>__receiptPrintCalls.length===2"))
  setval(envelope('b2'),'b2');ck(f'{w} empty receipt status differs from unavailable',receipt.count()==0 and 'لا توجد فواتير تطويرية' in pr.inner_text())
  setval(envelope());setval(envelope(),None,'stale');ck(f'{w} stale receipt data cleared',receipt.count()==0)
  setval(envelope());receipt.locator('summary').click();ck(f'{w} receipt preview no overflow',p.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
  setval(envelope());
  pj=fdev.locator('[data-ff360-pos-journal-count]');ck(f'{w} POS journal status counts',pj.count()==5 and fdev.locator('[data-ff360-pos-journal-count=events]').inner_text()=='6' and fdev.locator('[data-ff360-pos-journal-count=review_required]').inner_text()=='1')
  bad=envelope();bad['financial_development']['pos_journal_review']['posted']=99;setval(bad);ck(f'{w} contradictory reconciliation unavailable without hiding valid base',pj.count()==0 and fc.count()==7)
  bad=envelope();bad['financial_development'].pop('pos_journal_review');setval(bad);ck(f'{w} missing reconciliation not zero',pj.count()==0)
  bad=envelope();bad['financial_development']['pos_journal_review']['source']='other';setval(bad);ck(f'{w} unexpected reconciliation source rejected',pj.count()==0)
  setval(envelope('b3'),'b3');ck(f'{w} actual zero counts in branch scope',pj.count()==5 and fdev.locator('[data-ff360-pos-journal-count=events]').inner_text()=='0')
  setval(envelope(),None,'stale');ck(f'{w} stale POS journal hidden',pj.count()==0)
  bad=envelope();bad['financial_development']['commercial_activation']=True;setval(bad);ck(f'{w} invalid commercial flag rejected',fc.count()==0)
  bad=envelope();bad['financial_development']['drafts']=99;setval(bad);ck(f'{w} contradictory draft counts rejected',fc.count()==0)
  bad=envelope();bad.pop('financial_development');setval(bad);ck(f'{w} unavailable is not zero',fc.count()==0)
  p.locator('#ff360-home-button').click();p.wait_for_timeout(150);setval(envelope());home.locator('[data-module=cashboxes]').click();p.wait_for_timeout(150);setval(envelope());fdev=home.locator('[data-ff360-financial-dev]');fc=fdev.locator('[data-ff360-financial-count]');
  ck(f'{w} cashbox assigned desks correctly rendered',fc.count()==14 and fdev.locator('[data-ff360-financial-count=desks]').inner_text()=='4' and 'نقاط دون تعيين كاشير نشط: 1' in fdev.inner_text())
  ck(f'{w} voucher counts and posting statuses',fdev.locator('[data-ff360-financial-count=voucher_disbursements]').inner_text()=='2' and fdev.locator('[data-ff360-financial-count=voucher_reversed]').inner_text()=='1' and 'لا يعيد النقد للصندوق' in fdev.inner_text())
  bad=envelope();bad['financial_development']['voucher_posted']=99;setval(bad);ck(f'{w} inconsistent voucher counts rejected',fc.count()==0)
  setval(envelope('b3'),'b3');ck(f'{w} branch voucher counts isolated',fdev.locator('[data-ff360-financial-count=voucher_disbursements]').inner_text()=='0')
  setval(envelope('b3'),'b3');ck(f'{w} branch assignment shortage distinguished from missing data',fdev.locator('[data-ff360-financial-count=assigned_desks]').inner_text()=='0' and fdev.locator('[data-ff360-financial-count=desks]').inner_text()=='1')
  bad=envelope('b3');bad['financial_development']['branch_id']='b1';setval(bad,'b3');ck(f'{w} financial scope mismatch rejected',fc.count()==0)
  setval(envelope(),None,'stale');ck(f'{w} stale financial readiness rejected',fc.count()==0)
  setval(envelope());ck(f'{w} financial panel no overflow',p.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
  def open_inst(module):
   p.locator('#ff360-home-button').click();p.wait_for_timeout(150);setval(envelope());home.locator('[data-module='+module+']').click();p.wait_for_timeout(150);setval(envelope());return home.locator('[data-ff360-institutional-dev]')
  ins=open_inst('accounting');ic=ins.locator('[data-ff360-institutional-count]');ck(f'{w} accounting readiness counts',ic.count()==4 and ins.locator('[data-ff360-institutional-count="accounting.entries"]').inner_text()=='2')
  ck(f'{w} accounting reconciliation',ins.locator('[data-ff360-pos-journal-count=events]').inner_text()=='6')
  bad=envelope();bad['financial_development']['pos_journal_review']['posted']=1;bad['financial_development']['pos_journal_review']['unposted']=3;setval(bad);ck(f'{w} accounting updates on reconciliation-only change',ins.locator('[data-ff360-pos-journal-count=posted]').inner_text()=='1')
  setval(envelope('b1'),'b1');ck(f'{w} global chart hidden in branch scope',ins.locator('[data-ff360-institutional-count="accounting.accounts"]').inner_text()=='—')
  ins=open_inst('inventory');ic=ins.locator('[data-ff360-institutional-count]');ck(f'{w} inventory and purchases readiness',ic.count()==15 and ins.locator('[data-ff360-institutional-count="purchases.receipts"]').inner_text()=='2' and ins.locator('[data-ff360-institutional-count="inventory.in_transit"]').inner_text()=='1' and ins.locator('[data-ff360-institutional-count="purchases.matched_invoices"]').inner_text()=='1')
  mr=ins.locator('[data-ff360-material-preview]');mc=mr.locator('[data-ff360-material-count]');cards=mr.locator('[data-ff360-material-code]')
  ck(f'{w} approved reference preview separate from operating inventory',mc.count()==4 and cards.count()==2 and mr.locator('[data-ff360-material-count=approved]').inner_text()=='2' and ins.locator('[data-ff360-institutional-count="inventory.materials"]').inner_text()=='5')
  ck(f'{w} measured package shown without invented factor', 'العدد الفعلي' in mr.locator('[data-ff360-material-code=FF-MAT-008]').inner_text() and 'ليست مزامنة مباشرة' in mr.inner_text())
  bad=envelope();bad['institutional_development']['material_reference_preview']['snapshot']['cards'][1]['units'][0]['factor']=8;setval(bad);ck(f'{w} invalid measured reference rejected',cards.count()==0 and mc.count()==0 and ic.count()==15)
  bad=envelope();bad['institutional_development']['material_reference_preview']['snapshot']['approved']=99;setval(bad);ck(f'{w} contradictory material reference counts rejected',cards.count()==0)
  bad=envelope();bad['institutional_development']['material_reference_preview']=None;setval(bad);ck(f'{w} absent reference not zero',mc.count()==0)
  bad=envelope('b1');bad['institutional_development']['material_reference_preview']=envelope()['institutional_development']['material_reference_preview'];setval(bad,'b1');ck(f'{w} branch reference leak blocked',cards.count()==0 and mc.count()==0)
  setval(envelope());ck(f'{w} material preview no overflow',p.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
  cr=ins.locator('[data-ff360-stock-count-review]');cc=cr.locator('[data-ff360-stock-count]')
  ck(f'{w} count review preserves historical difference semantics',cc.count()==5 and cr.locator('[data-ff360-stock-count=observations]').inner_text()=='3' and cr.locator('[data-ff360-stock-count=variance_observed]').inner_text()=='1' and 'الجرد ليس تسوية' in cr.inner_text())
  bad=envelope();bad['institutional_development']['inventory_count_review']['matched']=99;setval(bad);ck(f'{w} contradictory count review rejected without hiding valid readiness',cc.count()==0 and ic.count()==15)
  bad=envelope();bad['institutional_development'].pop('inventory_count_review');setval(bad);ck(f'{w} absent count review not zero',cc.count()==0)
  bad=envelope('b1');bad['institutional_development']['inventory_count_review']['branch_id']=None;setval(bad,'b1');ck(f'{w} wrong count scope denied',cc.count()==0)
  setval(envelope('b1'),'b1');ck(f'{w} scoped branch count review',cc.count()==5 and cr.locator('[data-ff360-stock-count=observations]').inner_text()=='2')
  setval(envelope('b2'),'b2');ck(f'{w} actual zero count observations',cc.count()==5 and cr.locator('[data-ff360-stock-count=observations]').inner_text()=='0')
  setval(envelope());ck(f'{w} count review no overflow',p.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
  lr=ins.locator('[data-ff360-stock-limit-review]');lc=lr.locator('[data-ff360-stock-limit-count]')
  ck(f'{w} limit review identifies recorded pairs and unconfigured limits',lc.count()==8 and lr.locator('[data-ff360-stock-limit-count=pairs]').inner_text()=='6' and lr.locator('[data-ff360-stock-limit-count=not_configured]').inner_text()=='1')
  bad=envelope();bad['institutional_development']['inventory_limit_review']['below_minimum']=99;setval(bad);ck(f'{w} contradictory limit review rejected',lc.count()==0 and ic.count()==15)
  bad=envelope();bad['institutional_development']['inventory_limit_review']['configured']=0;setval(bad);ck(f'{w} impossible configured count rejected',lc.count()==0)
  bad=envelope();bad['institutional_development'].pop('inventory_limit_review');setval(bad);ck(f'{w} missing limit data not zero',lc.count()==0)
  bad=envelope('b1');bad['institutional_development']['inventory_limit_review']['branch_id']=None;setval(bad,'b1');ck(f'{w} limit review wrong scope denied',lc.count()==0)
  setval(envelope('b1'),'b1');ck(f'{w} scoped limit review',lc.count()==8 and lr.locator('[data-ff360-stock-limit-count=pairs]').inner_text()=='3')
  setval(envelope('b2'),'b2');ck(f'{w} actual zero pairs does not claim all reference materials complete',lc.count()==8 and lr.locator('[data-ff360-stock-limit-count=pairs]').inner_text()=='0' and 'الصفر لا يعني' in lr.inner_text())
  setval(envelope());ck(f'{w} limit review no overflow',p.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
  ins=open_inst('human_resources');ic=ins.locator('[data-ff360-institutional-count]');ck(f'{w} HR identity candidates visible globally',ic.count()==5 and ins.locator('[data-ff360-institutional-count="hr.candidates"]').inner_text()=='9')
  dr=ins.locator('[data-ff360-hr-day-review]');dc=dr.locator('[data-ff360-hr-day-count]')
  ck(f'{w} HR day review and revision counts',dc.count()==7 and dr.locator('[data-ff360-hr-day-count=review_records]').inner_text()=='5' and dr.locator('[data-ff360-hr-day-count=current_days]').inner_text()=='4' and dr.locator('[data-ff360-hr-day-count=superseded_records]').inner_text()=='1')
  bad=envelope();bad['institutional_development']['hr_day_review']['absence_review']=99;setval(bad);ck(f'{w} invalid HR day partition rejected',dc.count()==0 and ic.count()==5)
  bad=envelope();bad['institutional_development'].pop('hr_day_review');setval(bad);ck(f'{w} missing day review not zero',dc.count()==0)
  bad=envelope('b1');bad['institutional_development']['hr_day_review']['branch_id']=None;setval(bad,'b1');ck(f'{w} wrong HR day scope denied',dc.count()==0)
  setval(envelope('b1'),'b1');ck(f'{w} corrected absence not counted in branch review',dc.count()==7 and dr.locator('[data-ff360-hr-day-count=absence_review]').inner_text()=='0' and dr.locator('[data-ff360-hr-day-count=current_days]').inner_text()=='2')
  setval(envelope('b2'),'b2');ck(f'{w} actual zero review distinct from no evidence',dc.count()==7 and dr.locator('[data-ff360-hr-day-count=review_records]').inner_text()=='0')
  setval(envelope());ck(f'{w} day review no overflow or payroll assertion',p.evaluate('document.documentElement.scrollWidth<=innerWidth+1') and 'خصمًا ماليًا' in dr.inner_text())
  setval(envelope('b1'),'b1');print('HR SCOPE DIAGNOSTIC',w,'counts',ic.count(),'panel',ins.inner_text(),'branch',p.locator('#ffx-branch').input_value(),flush=True);ck(f'{w} HR global counts hidden by branch scope',ic.count()==0 and 'للنطاق العام فقط' in ins.inner_text())
  bad=envelope('b1');bad['institutional_development']['hr']=envelope()['institutional_development']['hr'];setval(bad,'b1');ck(f'{w} branch HR leak rejected',ic.count()==0 and 'غير متاحة' in ins.inner_text())
  ins=open_inst('reports');ic=ins.locator('[data-ff360-institutional-count]');ck(f'{w} combined readiness report',ic.count()==24)
  ck(f'{w} combined reports day review',ins.locator('[data-ff360-hr-day-count=current_days]').inner_text()=='4')
  ck(f'{w} combined reports limit review',ins.locator('[data-ff360-stock-limit-count=below_minimum]').inner_text()=='1')
  ck(f'{w} combined reports count review',ins.locator('[data-ff360-stock-count=observations]').inner_text()=='3')
  ck(f'{w} combined reports reference health',ins.locator("[data-ff360-reference-sync-count='employee.local_count']").inner_text()=='32')
  ck(f'{w} combined reports reconciliation',ins.locator('[data-ff360-pos-journal-count=events]').inner_text()=='6')
  gp=ins.locator('[data-ff360-gl-period]');ga=gp.locator('[data-ff360-gl-period-amount]');gx=gp.locator('[data-ff360-gl-period-export]')
  ck(f'{w} exact decimal period report and historical labels',ga.count()==4 and gp.locator('[data-ff360-gl-period-amount=debit]').inner_text()=='9007199254740993.01' and gp.locator('tbody tr').count()==2 and 'لا أرصدة افتتاحية' in gp.inner_text())
  with p.expect_download() as info: gx.click()
  gl_download=info.value;gl_raw=Path(gl_download.path()).read_bytes();gl_rows=list(csv.reader(io.StringIO(gl_raw.decode('utf-8-sig'))))
  ck(f'{w} exact separate journal CSV with formula neutralization',gl_download.suggested_filename=='FF360-journal-movements-all-2026-11-27-2026-12-03.csv' and gl_raw.startswith(bytes([239,187,191])) and len(gl_rows)==4 and gl_rows[1][7]=='9007199254740993.01' and gl_rows[2][5]=="'=QA formula" and gl_rows[3][7]==gl_rows[3][8])
  bad=envelope();bad['gl_period_review']['rows'][0]['debit']='9007199254740993.02';setval(bad);ck(f'{w} exact penny mismatch rejected',ga.count()==0 and gx.count()==0)
  bad=envelope();bad['gl_period_review']['totals']['credit']='9007199254740993.00';setval(bad);ck(f'{w} unbalanced totals rejected',ga.count()==0 and gx.count()==0)
  bad=envelope();bad['gl_period_review']['opening_balances_included']=True;setval(bad);ck(f'{w} unsupported opening balance assertion rejected',ga.count()==0)
  bad=envelope('b1');bad['gl_period_review']['branch_id']=None;setval(bad,'b1');ck(f'{w} global journal report denied in branch scope',ga.count()==0 and gx.count()==0)
  setval(envelope('b2'),'b2');ck(f'{w} empty period no invented amounts',ga.count()==0 and gx.count()==0 and 'لم تحتسب أرصدة صفرية' in gp.inner_text())
  bad=envelope();bad['gl_period_review'].update(status='review_required',valid_entries=0,review_required=1,row_count=0,details_status='not_available',totals=None,rows=[]);setval(bad);ck(f'{w} journal quality issue withholds export',ga.count()==0 and gx.count()==0 and 'المبالغ والتصدير محجوبان' in gp.inner_text())
  bad=envelope();bad['gl_period_review'].update(entries=101,valid_entries=101,row_count=201,details_status='limit_exceeded',rows=[]);bad['gl_period_review']['totals'].update(snapshot_groups=201,accounts=200,lines=202);setval(bad);ck(f'{w} bounded detail does not export partial rows',ga.count()==4 and gx.count()==0 and 'لا تصدير جزئي' in gp.inner_text())
  setval(envelope());ck(f'{w} journal report table scroll confined',ga.count()==4 and p.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
  exp=ins.locator('[data-ff360-readiness-export]')
  def read_export():
   with p.expect_download() as info:
    exp.click()
   download=info.value;raw=Path(download.path()).read_bytes()
   return download.suggested_filename,raw,list(csv.reader(io.StringIO(raw.decode('utf-8-sig'))))
  name,raw,rows=read_export();ck(f'{w} global CSV export exact counts and UTF-8 BOM',name=='FF360-development-readiness-all-2026-12-03.csv' and raw.startswith(bytes([239,187,191])) and len(rows)==72 and any(r[:3]==['مزامنة مراجع الموظفين','مطابقة المحتوى','المحتوى المحلي مطابق للقطة المقبولة'] for r in rows) and any(r[:3]==['مزامنة مراجع الموظفين','عدد المراجع المحلية','32'] for r in rows) and any(r[:3]==['رقابة الحدود','أزواج المادة والمخزن المسجلة','6'] for r in rows) and any(r[:3]==['مراجعات الأيام','الأيام ذات المراجعة الحالية','4'] for r in rows) and any(r[:3]==['رقابة الجرد','إجمالي سجلات الجرد','3'] for r in rows) and any(r[:3]==['مطابقة القيود','إجمالي أحداث المطابقة','6'] for r in rows) and any(r[:3]==['المخزون','إرساليات قيد النقل','1'] for r in rows) and any(r[:3]==['المشتريات','فواتير الموردين المطابقة','1'] for r in rows) and all(r[3]=='all' for r in rows[1:]))
  ck(f'{w} export includes source and excludes personal data',all(r[4] in ['A08 / institutional_development v1','A08 / ff360_pos_journal_review','A08 / ff360_inventory_count_review','A08 / ff360_hr_day_review_rollup','A08 / ff360_inventory_limit_review','A08 / ff360_reference_sync_health'] for r in rows[1:]) and not any('QA employee' in r for r in rows))
  setval(envelope('b1'),'b1');name,raw,rows=read_export();ck(f'{w} branch export scoped without global HR chart or supplier refs',name=='FF360-development-readiness-cairo-2026-12-03.csv' and len(rows)==41 and any(r[:3]==['رقابة الحدود','أزواج المادة والمخزن المسجلة','3'] for r in rows) and any(r[:3]==['مراجعات الأيام','الأيام ذات المراجعة الحالية','2'] for r in rows) and any(r[:3]==['رقابة الجرد','إجمالي سجلات الجرد','2'] for r in rows) and any(r[:3]==['مطابقة القيود','إجمالي أحداث المطابقة','0'] for r in rows) and all(r[3]=='cairo' and r[0] not in ['مراجعة الهوية الوظيفية','مزامنة مراجع الموظفين','مزامنة مراجع الموردين','محاولات المزامنة'] and r[1] not in ['حسابات الدليل','المواد المعرفة','مراجع الموردين التشغيلية','المراجع المتحقق منها'] for r in rows[1:]))
  bad=envelope();bad['institutional_development']['inventory']['in_transit']=99;setval(bad);ck(f'{w} contradictory transit counts rejected',ic.count()==0 and exp.count()==0)
  bad=envelope();bad['institutional_development']['purchases']['matched_receipts']=99;setval(bad);ck(f'{w} impossible matched receipt count rejected',ic.count()==0 and exp.count()==0)
  setval(envelope(),None,'stale');ck(f'{w} stale data export unavailable',exp.count()==0)
  setval(envelope())
  bad=envelope();bad['institutional_development']['accounting']['sealed_entries']=99;setval(bad);ck(f'{w} impossible journal count rejected',ic.count()==0)
  bad=envelope();bad['institutional_development']['commercial_activation']=True;setval(bad);ck(f'{w} commercial claim rejected',ic.count()==0)
  setval(envelope(),None,'stale');ck(f'{w} stale institutional report rejected',ic.count()==0)
  setval(envelope());ck(f'{w} institutional report no overflow',p.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
  p.locator('#ff360-home-button').click();p.wait_for_timeout(180);home.locator('[data-module=accounting]').click();p.wait_for_timeout(180)
  setval(envelope());ck(f'{w} accounting module contains separate period report',home.locator('[data-ff360-gl-period]').count()==1 and home.locator('[data-ff360-gl-period-export]').count()==1)
  ck(f'{w} module writes browser history',p.evaluate("history.state?.ff360?.module==='accounting'"))
  p.evaluate("history.back()");p.wait_for_timeout(300);ck(f'{w} device back returns to home',home.locator('[data-module=accounting]').count()==1 and p.evaluate("history.state?.ff360?.view==='home'"))
  p.evaluate("history.forward()");p.wait_for_timeout(300);ck(f'{w} forward restores authorized module',home.locator('[data-ff360-institutional-dev=accounting]').count()==1)
  p.locator('#ff360-home-button').click();p.wait_for_timeout(180);home.locator('[data-module=digital_menu]').click();p.wait_for_timeout(180);ck(f'{w} menu has order workflow action',home.locator('[data-ff360-menu-order]').count()==1)
  home.locator('[data-ff360-menu-order]').click();p.wait_for_timeout(180);ck(f'{w} menu opens existing new order route',p.evaluate("history.state?.ff360?.route==='new'"))
  p.evaluate("history.back()");p.wait_for_timeout(300);ck(f'{w} back from order route returns to menu module',home.locator('[data-ff360-menu-order]').count()==1)
  ck(f'{w} fixed deadline settings',p.evaluate("document.getElementById('ff4-minutes').readOnly && document.getElementById('ff5-age').readOnly"))
  p.evaluate("""()=>{client.auth={getSession:async()=>({data:{session:{access_token:'fixture-token'}},error:null})};const orig=window.fetch;window.__masterRequests=[];window.fetch=async(u,o)=>{if(!String(u).endsWith('/functions/v1/ff360-master-editor'))return orig(u,o);const a=JSON.parse(o.body);__masterRequests.push(a);return new Response(JSON.stringify(a.action==='list'?{ok:true,result:{source:'knowledge_hub_mirror',revision:12,rows:[{record_key:'FF-EMP-9999',expected_hash:'a'.repeat(64),data:{name:'موظف اختبار',branch:'القاهرة',duties:'كاشير',phone:'123'}}]}}:{ok:true,result:{saved:true,source:'knowledge_hub',revision:13}}),{status:200});};}""")
  p.locator('#ff360-home-button').click();home.locator('[data-module=human_resources]').click();ed=home.locator('[data-ff360-master-editor=employee]');ck(f'{w} employee reference editor present',ed.count()==1)
  ed.get_by_role('button',name='قراءة / تحديث البيانات').click();ed.locator('select').select_option('FF-EMP-9999');ck(f'{w} editor fills selected reference',ed.locator('input[name=name]').input_value()=='موظف اختبار')
  ed.locator('input[name=duties]').fill('كاشير ومدير فرع');ed.get_by_role('button',name='حفظ في القاعدة المعرفية').click();p.wait_for_timeout(100);ck(f'{w} editor sends only changed reference fields with source hash',p.evaluate("()=>{const x=__masterRequests.at(-1).request;return x.operation==='update'&&x.expected_hash==='a'.repeat(64)&&Object.keys(x.fields).length===1&&x.fields.duties==='كاشير ومدير فرع'}"))
  ck(f'{w} source receipt not local mutation','تم الحفظ في قاعدة المعرفة' in ed.inner_text() and ed.locator('form').is_hidden())
  p.locator('#ff360-home-button').click();home.locator('[data-module=inventory]').click();ck(f'{w} supplier reference editor present',home.locator('[data-ff360-master-editor=supplier]').count()==1)
  p.evaluate("()=>{data.role='customer_service';window.dispatchEvent(new Event('ff-assembly-snapshot-success'))}");p.wait_for_timeout(150);ck(f'{w} role change clears center',home.is_hidden() and home.locator('[data-ff360-live-metric]').count()==0);ck(f'{w} no unexpected JS errors',not errs)
  p.evaluate(fixture,'cashier');p.evaluate("""()=>{const previous=rpc;window.__branchMode='valid';rpc=async(n,a)=>n==='ff360_branch_manager_overview'?(__branchMode==='denied'?null:{schema_version:1,scope:'assigned_branch_only',branch_id:__branchMode==='wrong'?'invalid':'b1',business_day:'2026-12-04',as_of:new Date().toISOString(),orders_today:4,active_orders:2,completed_orders:2,late_orders:1}):previous(n,a);window.dispatchEvent(new Event('ff-luxe-session-reset'));window.dispatchEvent(new Event('ff-assembly-snapshot-success'));}""")
  bm=p.locator('#ff360BranchManager');metric=bm.locator('[data-ff360-branch-metric=late_orders]');toggle=bm.locator(':scope > .ff-menu-toggle')
  bm.wait_for(state='visible',timeout=5000);toggle.wait_for(state='visible',timeout=5000)
  ck(f'{w} branch overview starts folded with accessible control',toggle.get_attribute('aria-expanded')=='false' and not metric.is_visible())
  toggle.click();metric.wait_for(state='visible',timeout=5000)
  ck(f'{w} scoped concurrent branch manager overview',bm.is_visible() and metric.is_visible() and metric.inner_text()=='1' and p.locator('#cashierView').is_visible())
  p.evaluate("()=>{window.__branchRefreshProof=true;const old=rpc;rpc=async(n,a)=>{const r=await old(n,a);return n==='ff360_branch_manager_overview'&&r&&window.__branchRefreshProof?{...r,orders_today:5,late_orders:2}:r;};}")
  bm.locator('#ff360BranchManagerRefresh').click()
  p.wait_for_function("()=>document.querySelector('[data-ff360-branch-metric=late_orders]')?.textContent==='2'")
  ck(f'{w} branch refresh preserves open fold and control',toggle.count()==1 and toggle.get_attribute('aria-expanded')=='true' and metric.is_visible() and metric.inner_text()=='2')
  toggle.click();ck(f'{w} branch overview can fold after refresh',toggle.get_attribute('aria-expanded')=='false' and not metric.is_visible())
  toggle.click();ck(f'{w} branch overview reopens after refresh',metric.is_visible())
  p.evaluate("()=>{__branchMode='wrong'}");bm.locator('#ff360BranchManagerRefresh').click();p.wait_for_timeout(200);ck(f'{w} mismatched branch result rejected',bm.is_hidden() and bm.locator('[data-ff360-branch-metric]').count()==0 and toggle.count()==0)
  p.evaluate("()=>{__branchMode='valid';window.dispatchEvent(new Event('ff-luxe-session-reset'));window.dispatchEvent(new Event('ff-assembly-snapshot-success'));}");toggle.wait_for(state='visible',timeout=5000);toggle.click();ck(f'{w} authorized branch response recreates fold after denial',metric.is_visible() and toggle.count()==1)
  p.evaluate("()=>{__branchMode='denied';window.dispatchEvent(new Event('ff-luxe-session-reset'));window.dispatchEvent(new Event('ff-assembly-snapshot-success'));}");p.wait_for_timeout(200);ck(f'{w} ordinary cashier sees no management metrics',bm.is_hidden())
  ck(f'{w} branch panel no unexpected JS errors',not errs);c.close()
 b.close()
print('SUMMARY',len(checks),'/',len(checks));(wr/'test-aux-results.json').write_text(json.dumps(checks,ensure_ascii=False))
