"""A10 browser acceptance: report filter contract, restricted data, actual PDF/CSV and no operational writes."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from playwright.sync_api import sync_playwright
root=Path(__file__).resolve().parents[1]
out=root/"a10-evidence";out.mkdir(exist_ok=True)
server=ThreadingHTTPServer(("127.0.0.1",0),partial(SimpleHTTPRequestHandler,directory=root))
Thread(target=server.serve_forever,daemon=True).start()
origin=f"http://127.0.0.1:{server.server_port}/"
fixture="""async role=>{
 document.body.dataset.access='staff';document.body.classList.remove('ff-booting');
 document.getElementById('loginOverlay').classList.add('hidden');
 user={id:'qa-'+role,email:'qa@example.invalid'};
 const b={id:'b1',code:'cairo',name:'القاهرة'};
 const b2={id:'b2',code:'sam_mall',name:'سام مول'};
 const b3={id:'b3',code:'khamseen',name:'الخمسين'};
 const branches=['manager','customer_service','supervisor'].includes(role)?[b,b2,b3]:[b];
 selfPermissions={create_order:['manager','customer_service'].includes(role),view_reports:['manager','supervisor','customer_service'].includes(role),edit_order:true,assign_driver:true};
 const orders=[{id:'qa-order',number:123,branch_id:b.id,area:'منطقة تجريبية',status:'sent',phase:'assigned',cashier_stage:'waiting',driver_name:'موصل تجريبي',created_at:new Date().toISOString(),items:[]}];
 window.__a06Calls=[];window.__a09Grant=null;window.__a09DesignRows=[];window.__a09Content=[];
 client={channel:()=>{const ch={on:(event,cfg,fn)=>{if(cfg?.table==='ff_a09_grant_events')window.__a09GrantSignal=fn;return ch},subscribe:()=>ch};return ch},removeChannel:async()=>true};
 rpc=async(name,args={})=>{
  window.__a06Calls.push({name,args});
  if(name==='ff_content_effective')return window.__a09Content||[];
  if(name==='ff82_my_grant')return window.__a09Grant?[window.__a09Grant]:[];
  if(name==='ff82_manager_accounts')return [{user_id:'qa-cashier',display_name:'موظف اختباري',role:'cashier',branch_id:'b1',branch_name:'القاهرة'}];
  if(name==='ff82_manager_grants')return window.__a09Grant?[window.__a09Grant]:[];
  if(name==='ff82_manager_audit')return [{id:91,created_at:'2026-11-25T01:00:00Z',actor_id:'qa-cashier',action:'design_publish',outcome:'denied',reason:'manager_only:revoked',attempted_revision:902,effect:'no_change'}];
  if(name==='ff_a09_set_grant'){
   window.__a09Grant={id:901,recipient:args.p_recipient,role_scope:'cashier',branch_id:args.p_branch,screen:args.p_screen,capabilities:args.p_capabilities,edit_kinds:args.p_kinds,starts_at:args.p_start,ends_at:args.p_end};return 901;
  }
  if(name==='ff82_delegate_catalog')return [];
  if(name==='ff_a09_design_context')return {pack:'D01',style_config:{accent:'red'},screen:'cashier'};
  if(name==='ff_a09_design_history')return window.__a09DesignRows||[];
  if(name==='ff_a09_design_draft'){
   const id=902+window.__a09DesignRows.length;window.__a09DesignRows.unshift({id,actor_id:user.id,role_scope:role,branch_id:'b1',screen_scope:'cashier',device:args.p_device,pack:'D01',draft_name:args.p_name,style_config:args.p_patch,published_at:null});return {ok:true,revision:id};
  }
  if(name==='ff_a09_design_review')return {ok:true};
  if(name==='ff_a06_nav_scope')return {role,revision:null,mode:'accordion',drawer_width:280,bar:null};
  if(name==='ff_burger_my_branch')return {role,branches:[b]};
  if(name==='ff_v12_assembly_snapshot')return {role:'assembly',branch:b,orders:[]};
  if(name==='ff_burger_menu'||name==='ff_burger_list')return [];
  if(name==='ff_burger_online_status')return [];
  if(name==='ff80_dashboard_metrics')return {role,business_day:'2026-11-25',orders_today:1,late_today:0,completed_today:0,available_drivers:0};
  if(name==='ff49_catalog')return [{id:'qa-item',name:'تشكن فرايز',price:1500,active:true,parser_aliases:['تشكن']}];
  if(name==='ff_a07_effective_designs')return window.__a07Rows||{};
  if(name==='ff_a07_design_catalog')return window.__a07Catalog||[];
  if(name==='ff_a07_named_design')return 4321;
  if(name==='ff81_effective_design')return null;
  return [];
 };
 data={role,branches,orders:role==='manager'||role==='customer_service'||role==='supervisor'?orders:[],drivers:[],offers:[],driver_id:'qa-driver',my_presence:'offline'};
 if(role==='assembly'){await ffV12Start();return}
 if(role==='burger_kitchen'){data=null;await window.ffBurgerStart();return}
 draw();
}"""

from subprocess import run
bundle=root/"node_modules/html2pdf.js/dist/html2pdf.bundle.min.js"
assert bundle.is_file()
with sync_playwright() as pw:
 browser=pw.chromium.launch(channel="chrome")
 ctx=browser.new_context(viewport={"width":390,"height":850},service_workers="block",reduced_motion="reduce",accept_downloads=True)
 def route(r):
  if r.request.url.startswith(origin):r.continue_()
  elif "html2pdf.js@" in r.request.url:r.fulfill(path=str(bundle),content_type="application/javascript")
  else:r.abort()
 ctx.route("**/*",route)
 page=ctx.new_page();page.goto(origin,wait_until="load");page.evaluate(fixture,"manager")
 # Legacy operational report: null means withheld/no sample, not zero; stale asynchronous reports and exports fail closed.
 page.evaluate("""async()=>{
 const previous=rpc;
 const from='2026-11-25',to='2026-11-25';
 $('ff40From').value=from;$('ff40To').value=to;ff40SetBranches();$('ff40ReportBranch').value='b1';
 let response={from,to,branch_id:'b1',totals:{orders:3,delivered:1,in_progress:1,awaiting_assignment:1,cancelled:0,delivered_order_value:null,delivered_delivery_fees:0,avg_delivery_minutes:null},branches:[],days:[],drivers:[]};
 rpc=async(name,args)=>name==='ff40_operations_report'?response:previous(name,args);
 await ff40LoadReport();
 if(!ff40ReportData||$('ff40ExportCSV').disabled)throw Error('legacy report did not load');
 const cards=[...$('ff40KPIs').querySelectorAll('.ff40-kpi')].map(x=>x.textContent);
 if(cards[5]!=='—'||cards[6]==='—'||cards[7]!=='—')throw Error('null/zero presentation incorrect');
 let resolve;rpc=(name,args)=>name==='ff40_operations_report'?new Promise(r=>resolve=r):previous(name,args);
 const pending=ff40LoadReport();$('ff40ReportBranch').value='b2';$('ff40ReportBranch').dispatchEvent(new Event('change'));
 resolve(response);await pending;
 if(ff40ReportData||!$('ff40ExportCSV').disabled||$('ff40KPIs').children.length)throw Error('stale response survived filter change');
 $('ff40ReportBranch').value='b1';
 rpc=async(name,args)=>name==='ff40_operations_report'?response:previous(name,args);
 await ff40LoadReport();
 let reads=0;rpc=async(name,args)=>{if(name==='ff40_operations_report'){reads++;throw Error('session revoked')}return previous(name,args)};
 await ff40Export();
 if(reads!==1||ff40ReportData||!$('ff40ExportCSV').disabled||$('ff40KPIs').children.length)throw Error('revoked CSV was not withheld');
 rpc=previous;ff40InvalidateReport();
 }""")
 print('PASS F11 legacy null/zero distinction, delayed filter response and revalidated CSV denial',flush=True)
 page.evaluate("""()=>{
 const prior=rpc;
 window.a10Revoked=false;window.a10Escalated=false;window.a10DetailsChanged=false;window.a10SourceDrift='';window.a10Presets=[];window.a10Shared=[];window.a10GrantRows=[];window.a10Approval=null;window.a10MutationCase='';
 Object.defineProperty(navigator,'canShare',{configurable:true,value:()=>true});
 Object.defineProperty(navigator,'share',{configurable:true,value:async payload=>{const f=payload.files[0];window.a10Shared.push({name:f.name,type:f.type,header:await f.slice(0,4).text()})}});
 window.__a09Content=[{content_key:'reports.section.items',body:'أصناف مخصصة اختباريًا'},{content_key:'reports.section.finance',body:'ملخص مخصص'},{content_key:'reports.pdf_title',body:'عنوان PDF مخصص'},{content_key:'reports.pdf_note',body:'ملاحظة PDF مخصصة'}];
 rpc=async(name,args={})=>{
 if(name==='ff_a10_reporting_center'){
 window.__a06Calls.push({name,args});
 const manager=data.role==='manager',money=manager&&!window.a10Revoked;
 return {from:args.p_from,to:args.p_to,role:data.role,scope:window.a10SourceDrift==='missing_scope'?'':'فرع اختبار',access_key:window.a10Revoked?'revoked':'allowed',generated_at:window.a10SourceDrift==='older_stamp'?'2026-11-25T03:59:59.999999+03:00':
 window.a10SourceDrift==='same_instant'?'2026-11-25T04:00:00.000000+03:00':
 window.a10SourceDrift==='later_stamp'?'2026-11-25T01:00:00.000001Z':
 !window.a10Approval&&window.a10MutationCase==='approval_before_verify'?'2026-11-25T01:00:00.000001Z':
 window.a10Approval?(window.a10MutationCase==='approval_stale_read'?'2026-12-11T00:00:00.123455Z':'2026-12-11T00:00:00.123456Z'):
 window.a10SourceDrift==='invalid_stamp'?'invalid':window.a10SourceDrift==='missing_stamp'?null:window.a10SourceDrift==='calendar_stamp'?'2026-02-31T01:00:00Z':window.a10SourceDrift==='rollover_stamp'?'2026-11-25T24:00:00Z':'2026-11-25T01:00:00Z',
 available_sections:window.a10Approval&&window.a10MutationCase==='approval_section_drift'?['summary','approval']:money?['summary','finance','orders','branches','drivers','staff','areas','items','ratings','cases','attendance','analytics','comparisons','approval']:['summary','orders','items'],
 branches:[{id:'b1',name:'القاهرة'}],driver_options:[{id:'d1',name:'موصل تجريبي',branch_id:'b1'}],
 filter_options:{staff:[{id:'s1',name:'موظف تجريبي'}],areas:['منطقة اختبار'],items:['صنف اختبار']},
 filters:{branch:args.p_branch,driver:args.p_driver,staff:args.p_staff,area:args.p_area,item:window.a10SourceDrift==='scope_echo'?'wrong-scope':args.p_item,status:args.p_status},partial_order_filter:window.a10SourceDrift==='partial_flag'?!(args.p_staff||args.p_area||args.p_item||args.p_status):!!(args.p_staff||args.p_area||args.p_item||args.p_status),
 totals:{orders:(window.a10SourceDrift==='totals'||(window.a10Approval&&window.a10MutationCase==='approval_total_drift'))?4:3,delivered:2,cancelled:1,pending:0,late_pending:0,late_completed:1,late:1,net:money?4000:undefined,item_sales:money?3200:undefined,delivery_fees:money?800:undefined,fastest_minutes:20,rating_avg:2,low_ratings:1},
 finance_evidence:money?{confirmed_received:1400,fee_collection_confirmed:250,draft_received:2200,confirmed_difference:100,closed_statements:1,fees_need_review:0}:undefined,
 items:[{item_name:'=HYPERLINK("bad")',quantity:(window.a10SourceDrift==='items'||(window.a10Approval&&window.a10MutationCase==='approval_item_drift'))?3:2,revenue:money?1000:undefined}],
 branch_rows:[{branch_name:'القاهرة',orders:window.a10SourceDrift==='branch_rows'?4:3,delivered:2,cancelled:1,net:money?4000:undefined}],
 offer_performance:[{offer_name:'عرض مثبت',orders:1,quantity:window.a10SourceDrift==='offer_performance'?3:2,registered_value:money?1000:undefined}],
 internal_low_ratings:money?[{rating_id:'r1',order_number:123,rater_role:'cashier',stars:2,note:window.a10DetailsChanged?'REPLACED-QA':'PRIVATE-QA'}]:[],
 cashier_coordination:[],late_orders:[{order_number:123,branch_name:'فرع اختبار',delivery_minutes:window.a10SourceDrift==='closed_duration'?80:70,status:'delivered',created_at:'2026-11-25T01:00:00Z'},{order_number:124,branch_name:'فرع اختبار',delivery_minutes:window.a10SourceDrift==='open_duration'?90:75,status:'assigned',created_at:'2026-11-25T01:00:00Z'}],attendance:[{report_day:args.p_from,driver_name:'موصل اختبار',sessions:1,actual_first_checkin:'2026-11-24T04:00:00Z',actual_last_checkout:null,open_session:true,first_checkin:'2026-11-24T05:00:00Z',last_checkout:'2026-11-24T23:00:00Z',work_hours:18}],days:window.a10MetricEvidence?[{work_day:'2026-11-23',orders:2,net:null},{work_day:'2026-11-24',orders:0,net:0},{work_day:'2026-11-25',orders:null,net:50}]:[{work_day:args.p_from,orders:window.a10SourceDrift==='days'?4:3,net:money?4000:undefined}],hourly:window.a10MetricEvidence?[{hour_of_day:8,orders:null},{hour_of_day:9,orders:0},{hour_of_day:10,orders:3}]:[],comparison:window.a10MetricEvidence?{today:{orders:null,net:null},yesterday:{orders:4,net:100}}:{today:{orders:3,delivered:2,net:money?4000:undefined}},
 approval:money&&!args.p_driver&&!args.p_staff&&!args.p_area&&!args.p_item&&!args.p_status&&args.p_from===args.p_to?(window.a10Approval||{}):{},reservation_summary:{total:1,collected:1},dispatch:{offered:2,accepted:1},assignment_review:{manual_requests:2,assigned_without_manual_record:1,automatic_confirmed:1,manual_confirmed:1,special_direct_confirmed:1,evidence_events:3},additions:{count:1,invoiced_count:1},settlements:money?[]:undefined,
 ...Object.fromEntries(Object.entries(window.a10Limited||{}).map(([key,n])=>[key,Array.from({length:n},(_,k)=>key==='complaints'?{subject:'شكوى '+(k+1),status:'open',branch_name:'القاهرة'}:key==='areas'?{area_name:'منطقة '+(k+1),orders:1,delivered:1,new_customers:0}:{order_number:k+1,branch_name:'القاهرة',reason:'سبب',created_at:'2026-11-25T01:00:00Z'})]))};
 }
 if(name==='ff_report_preset_list')return window.a10Presets;
 if(name==='ff_report_preset_save'){if(window.a10MutationCase!=='preset_missing')window.a10Presets=[{id:'preset-1',title:args.p_title,sections:args.p_sections,trend:args.p_trend}];return null}
 if(name==='ff_a10_report_grants')return {accounts:[{id:'s1',name:'موظف تجريبي'}],grants:window.a10GrantRows};
 if(name==='ff_a10_report_grant'){window.a10Grant=args;if(window.a10MutationCase==='grant_false')return false;if(window.a10MutationCase!=='grant_missing'){window.a10GrantRows=window.a10GrantRows.filter(g=>g.user_id!==args.p_user||g.section!==args.p_section);if(args.p_allowed!==null)window.a10GrantRows.push({user_id:args.p_user,section:args.p_section,allowed:args.p_allowed})}return true}
 if(name==='ff76_report_approval_save'){if(window.a10MutationCase==='approval_false')return {approved:false};const earlier=window.a10MutationCase==='approval_before_verify';const ack={approved:true,manager_name:args.p_manager_name.trim()||'QA manager',approved_at:earlier?'2026-11-25T01:00:00Z':window.a10MutationCase==='approval_invalid_time'?'2026-02-31T00:00:00Z':'2026-12-11T00:00:00.123456Z',notes:args.p_notes};if(window.a10MutationCase!=='approval_missing')window.a10Approval={manager_name:ack.manager_name,manager_notes:ack.notes,approved_at:earlier?'2026-11-25T04:00:00+03:00':window.a10MutationCase==='approval_time_drift'?'2026-12-11T00:00:00.123457Z':window.a10MutationCase==='approval_invalid_time'?ack.approved_at:'2026-12-11T03:00:00.123456+03:00'};return ack}
 if(name==='ff_a10_escalate_rating'){window.a10Escalated=args;return {ok:true,case_id:'00000000-0000-4000-8000-000000000001',already_exists:false}}
 return prior(name,args);
 };
 }""")
 # Exercise the real institutional reports entry instead of opening a hidden legacy panel.
 page.locator('#ff360-primary [data-module="reports"]').click()
 page.locator('#ff360-primary [data-route="reports"]').click()
 page.locator('#ff76Body [data-report-section=finance]').wait_for()
 assert 'أصناف مخصصة اختباريًا' in page.locator('#ff76Body [data-report-section=items] h3').inner_text()
 assert 'المبالغ المسجلة ورسوم التوصيل' in page.locator('#ff76Body [data-report-section=finance] h3').inner_text()
 assert 'ملخص مخصص' in page.locator('#ff76Body [data-report-section=finance] h3').inner_text()
 assert "تحصيل مثبت" in page.locator('#ff76Body').inner_text()
 assert "أداء العروض" in page.locator('#ff76Body').inner_text()
 assert "إسناد تلقائي مؤكد بالسجل الجديد" in page.locator('#ff76Body').inner_text()
 assert "إسناد مباشر خاص موثق" in page.locator('#ff76Body').inner_text()
 assert "جلسة مفتوحة" in page.locator('#ff76Body [data-report-section=attendance]').inner_text()
 assert "خروج مسجل فعليًا" in page.locator('#ff76Body [data-report-section=attendance]').inner_text()
 assert "PRIVATE-QA" in page.locator('#ff76Body').inner_text()

 # Existing manual quality follow-up: one in-flight request across redraws; exact acknowledgement.
 page.evaluate("""()=>{const prev=rpc;window.qualityOriginalRPC=prev;window.qualityOriginalPrompt=window.prompt;window.qualityCalls=0;window.prompt=()=> 'سبب متابعة تجريبي مستقل';
 rpc=async(n,a)=>{if(n==='ff_a10_escalate_rating'){window.qualityCalls++;return await new Promise(r=>window.finishQuality=r)}return prev(n,a)}}""")
 page.locator('#ffA10RatingEscalateSave').click()
 page.wait_for_function("typeof window.finishQuality==='function'")
 page.locator('#ff76Trend').select_option('weekly')
 assert page.locator('#ffA10RatingEscalateSave').is_disabled() and page.locator('#ffA10RatingEscalate').is_disabled()
 page.locator('#ffA10RatingEscalateSave').evaluate("e=>e.click()")
 assert page.evaluate("window.qualityCalls")==1
 page.evaluate("window.finishQuality({ok:true,case_id:'00000000-0000-4000-8000-000000000001',already_exists:false})")
 page.wait_for_function("document.getElementById('ff76Status').textContent.includes('أكد الخادم إنشاء')")
 assert page.locator('#ffA10RatingEscalateSave').is_enabled()
 for ack,expected in [({'ok':True,'case_id':'00000000-0000-4000-8000-000000000001','already_exists':True},'أكد الخادم وجود'),({'ok':False,'already_exists':False},'لم تتأكد نتيجة')]:
  page.locator('#ffA10RatingEscalateSave').click()
  page.evaluate("(ack)=>window.finishQuality(ack)",ack)
  page.wait_for_function("(expected)=>document.getElementById('ff76Status').textContent.includes(expected)",arg=expected)
 page.evaluate("window.prompt=()=> 'قصير'")
 page.locator('#ffA10RatingEscalateSave').click()
 assert page.evaluate("window.qualityCalls")==3
 page.evaluate("window.prompt=()=> 'سبب متابعة تجريبي مستقل'")
 page.locator('#ffA10RatingEscalateSave').click()
 page.wait_for_function("window.qualityCalls===4")
 page.locator('#ff76Run').click()
 page.locator('#ffA10RatingEscalateSave').wait_for()
 assert page.locator('#ffA10RatingEscalateSave').is_disabled()
 page.evaluate("window.finishQuality({ok:true,case_id:'00000000-0000-4000-8000-000000000001',already_exists:false})")
 page.wait_for_function("!document.getElementById('ffA10RatingEscalateSave').disabled")
 assert 'أكد الخادم إنشاء' not in page.locator('#ff76Status').text_content()
 page.evaluate("()=>{rpc=window.qualityOriginalRPC;window.prompt=window.qualityOriginalPrompt}")
 page.locator('#ff76Trend').select_option('daily')
 print('PASS F11 quality follow-up exact acknowledgement, redraw, note bounds and stale report response',flush=True)


 # Exact renderer: missing, real zero and partial groups must remain distinct.
 page.evaluate("window.a10MetricEvidence=true")
 page.locator('#ff76Run').click()
 page.wait_for_function("document.querySelector('#ff76Body [data-report-section=analytics] .r-bars .r-barcol:last-child span:last-child')?.textContent==='2026-11-25'")
 chart=page.locator('#ff76Body [data-report-section=analytics] .r-bars')
 def chart_values(i):
  return chart.nth(i).locator('.r-barcol').evaluate_all("nodes=>nodes.map(n=>[n.firstElementChild.textContent,n.lastElementChild.textContent,n.querySelector('.r-bar').style.height,n.querySelector('.r-bar').style.visibility])")
 daily_orders=chart_values(0);daily_net=chart_values(1);hourly=chart_values(2)
 assert daily_orders[0][0]!='—' and daily_orders[0][2]!='0px'
 assert daily_orders[1][0]!='—' and daily_orders[1][2:] == ['0px','hidden']
 assert daily_orders[2][0]=='—' and daily_orders[2][2:] == ['0px','hidden']
 assert daily_net[0][0]=='—' and daily_net[1][0]!='—' and daily_net[1][2]=='0px'
 assert hourly[0][0]=='—' and hourly[1][0]!='—' and hourly[1][2]=='0px'
 comparisons=page.locator('#ff76Body [data-report-section=comparisons] .r-kpi b').all_text_contents()
 assert comparisons==['لا تتوفر مقارنة']*4,comparisons
 assert 'بعض المؤشرات غير مكتملة' in page.locator('#ff76Body').inner_text()
 for mode in ('weekly','monthly'):
  page.locator('#ff76Trend').select_option(mode)
  assert len(chart_values(0))==1 and chart_values(0)[0][0]=='—'
  assert len(chart_values(1))==1 and chart_values(1)[0][0]=='—'
 page.locator('#ff76Trend').select_option('daily')
 with page.expect_download(timeout=30000) as metric_csv:page.locator('#ff76CSV').click()
 metric_csv.value.save_as(out/'metric-evidence.csv')
 import csv as csv_reader
 with (out/'metric-evidence.csv').open(encoding='utf-8-sig',newline='') as csv_file:
  metric_rows=list(csv_reader.reader(csv_file))
 assert ['—','2026-11-25'] in metric_rows and ['—','2026-11-23'] in metric_rows
 assert not any('NaN' in cell for row in metric_rows for cell in row)
 print('PASS F11 daily/weekly/monthly/hourly null vs zero, missing comparisons and CSV evidence',flush=True)
 # F11 #431: a table that reached the server's row limit says so on screen and in CSV and Excel.
 limit_note='يعرض هذا الجدول '
 assert page.locator('#ff76Body',has_text=limit_note).count()==0,'short tables carry no note'
 page.evaluate("window.a10Limited={complaints:80,cancellations:70,areas:39}")
 page.locator('#ff76Run').click()
 page.wait_for_function("document.querySelector('#ff76Body [data-report-section=cases]')?.textContent.includes('شكوى 80')")
 notes=page.locator('#ff76Body p',has_text=limit_note)
 assert notes.count()==2,notes.all_inner_texts()
 assert notes.evaluate_all("ps=>ps.map(p=>p.closest('[data-report-section]').dataset.reportSection+':'+p.previousElementSibling.querySelectorAll('tbody tr').length)")==['orders:70','cases:80']
 with page.expect_download(timeout=30000) as limited_csv:page.locator('#ff76CSV').click()
 limited_csv.value.save_as(out/'limited.csv')
 assert (out/'limited.csv').read_text(encoding='utf-8-sig').count(limit_note)==2
 with page.expect_download(timeout=30000) as limited_xlsx:page.locator('#ff76Excel').click()
 limited_xlsx.value.save_as(out/'limited.xlsx')
 from openpyxl import load_workbook as limited_reader
 limited_book=limited_reader(out/'limited.xlsx');assert sum(limit_note in str(c.value) for row in limited_book.active.iter_rows() for c in row)==2;limited_book.close()
 page.evaluate("delete window.a10Limited")
 print('PASS F11 #431 limited report tables are marked on screen, in CSV and in Excel',flush=True)
 page.evaluate("window.a10MetricEvidence=false")
 page.locator('#ff76Run').click()
 page.locator('#ff76Body [data-report-section=finance]').wait_for()
 page.locator('#ff76Branch').select_option('b1');page.locator('#ff76Run').click()
 page.locator('#ff76Body [data-report-section=finance]').wait_for()
 for field,val in [('ff76Driver','d1'),('ffA10Staff','s1'),('ffA10Area','منطقة اختبار'),('ffA10Item','صنف اختبار'),('ffA10Status','delivered')]:page.locator('#'+field).select_option(val)
 page.locator('#ff76Run').click();page.locator('#ff76Body [data-report-section=finance]').wait_for()
 args=page.evaluate("()=>window.__a06Calls.filter(x=>x.name==='ff_a10_reporting_center').at(-1).args")
 assert args["p_branch"]=="b1" and args["p_driver"]=="d1" and args["p_staff"]=="s1" and args["p_area"]=="منطقة اختبار" and args["p_item"]=="صنف اختبار" and args["p_status"]=="delivered"
 assert page.locator('#ff76ApprovalBox').is_hidden()
 # Positive and contradictory mutation acknowledgements use only this local RPC fixture.
 for mode in ('grant_false','grant_missing'):
  page.evaluate("(mode)=>window.a10MutationCase=mode",mode)
  if not page.locator('#ffA10Grants').evaluate("e=>e.open"):page.locator('#ffA10Grants summary').click()
  page.wait_for_function("!document.getElementById('ffA10GrantSave').disabled")
  page.locator('#ffA10GrantUser').select_option('s1');page.locator('#ffA10GrantSection').select_option('finance');page.locator('#ffA10GrantAllowed').select_option('false');page.locator('#ffA10GrantSave').click()
  page.wait_for_function("document.getElementById('ffA10GrantStatus').textContent.includes('أعد إعداد التقرير للتحقق')")
  assert 'تم حفظ التفويض' not in page.locator('#ffA10GrantStatus').text_content()
  assert page.locator('#ffA10GrantSave').is_disabled()
  page.locator('#ff76Run').click();page.locator('#ff76Body [data-report-section=finance]').wait_for()
 page.evaluate("window.a10MutationCase=''")
 if page.locator('#ffA10Grants').evaluate("e=>e.open"):page.locator('#ffA10Grants summary').click()
 page.locator('#ffA10Grants summary').click()
 page.evaluate("""()=>{const prev=rpc;rpc=async(n,a)=>{
  if(n==='ff_a10_report_grant'){rpc=prev;await new Promise(r=>window.finishGrant=r)}
  return prev(n,a)
 }}""")
 page.locator('#ffA10GrantUser').select_option('s1');page.locator('#ffA10GrantSection').select_option('finance');page.locator('#ffA10GrantAllowed').select_option('false');page.locator('#ffA10GrantSave').click()
 page.wait_for_function("typeof window.finishGrant==='function'")
 for field in ('User','Section','Allowed'):assert page.locator('#ffA10Grant'+field).is_disabled()
 page.evaluate("window.finishGrant()")
 assert page.evaluate("window.a10Grant.p_allowed===false")
 page.wait_for_function("document.getElementById('ffA10GrantStatus').textContent==='تم حفظ التفويض والتحقق منه'")
 for field in ('User','Section','Allowed'):assert page.locator('#ffA10Grant'+field).is_enabled()
 page.locator('#ffA10GrantAllowed').select_option('true')
 assert not page.locator('#ffA10GrantStatus').text_content()
 page.locator('#ff76Mode').select_option('custom')
 page.locator('#ff76Choices input').evaluate_all("nodes=>nodes.forEach(n=>{n.checked=n.value==='items';n.dispatchEvent(new Event('change',{bubbles:true}))})")
 assert page.locator('#ff76Body [data-report-section]').count()==1
 page.locator('details:has(#ff76PresetName) summary').click()
 page.evaluate("window.a10MutationCase='preset_missing'")
 page.locator('#ff76PresetName').fill('قالب غير مؤكد')
 page.locator('#ff76SavePreset').click()
 page.wait_for_function("document.getElementById('ff76PresetStatus').textContent.includes('لم تطابق')")
 assert page.locator('#ff76UsePreset').is_disabled()
 page.evaluate("window.a10MutationCase=''")
 page.locator('#ff76Run').click();page.locator('#ff76Body [data-report-section=items]').wait_for()
 page.wait_for_function("!document.getElementById('ff76SavePreset').disabled")
 page.locator('#ff76PresetName').fill('اختبار قالب الأصناف')
 page.locator('#ff76SavePreset').click()
 page.wait_for_function("()=>document.querySelector('#ff76PresetStatus').textContent.includes('حُفظ')")
 page.locator('#ff76Mode').select_option('full')
 # Apply the selected saved snapshot.
 page.locator('#ff76UsePreset').click()
 assert page.locator('#ff76Body [data-report-section]').count()==1
 assert page.locator('#ff76Body [data-report-section=items]').count()==1
 print('PASS STEP10 report preset round trip and verified dispatch labels',flush=True)
 # A later edit must not be reported as saved by an earlier request.
 page.evaluate("""()=>{const prev=rpc;rpc=async(n,a)=>{
  if(n==='ff_report_preset_save'){rpc=prev;await new Promise(r=>window.finishPreset=r)}
  return prev(n,a)
 }}""")
 page.locator('#ff76PresetName').fill('قالب قبل التعديل')
 page.locator('#ff76SavePreset').click()
 page.wait_for_function("typeof window.finishPreset==='function'")
 page.locator('#ff76PresetName').fill('مسودة جديدة')
 page.evaluate("window.finishPreset()")
 page.wait_for_function("document.getElementById('ff76PresetStatus').textContent.includes('غير محفوظة')")
 assert page.locator('#ff76PresetName').input_value()=='مسودة جديدة'
 assert page.evaluate("window.a10Presets[0].title==='قالب قبل التعديل'")
 page.locator('#ff76PresetName').fill('مسودة لاحقة')
 assert not page.locator('#ff76PresetStatus').text_content()
 # Real checkbox events must clear feedback via the delegated change listener.
 summary_box=page.locator('#ff76Choices input[value="summary"]')
 assert not summary_box.is_checked()
 page.locator('#ff76PresetList').select_option('قالب قبل التعديل')
 # Apply the selected saved snapshot.
 page.locator('#ff76UsePreset').click()
 assert page.locator('#ff76PresetStatus').text_content()
 summary_box.check()
 assert not page.locator('#ff76PresetStatus').text_content()
 summary_box.uncheck()
 # Delay the readback itself. Changing sections and period must leave the
 # user's new report intact while the stored snapshot remains unchanged.
 page.evaluate("""()=>{const prev=rpc;rpc=async(n,a)=>{
  if(n==='ff_report_preset_list'){rpc=prev;await new Promise(r=>window.finishList=r)}
  return prev(n,a)
 }}""")
 page.locator('#ff76PresetName').fill('قالب قبل تغيير الأقسام')
 page.locator('#ff76SavePreset').click()
 page.wait_for_function("typeof window.finishList==='function'")
 assert page.locator('#ff76SavePreset').is_disabled()
 assert page.locator('#ff76UsePreset').is_disabled()
 summary_box.check()
 page.locator('#ff76Trend').select_option('weekly')
 page.evaluate("window.finishList()")
 page.wait_for_function("document.getElementById('ff76PresetStatus').textContent.includes('غير محفوظة')")
 assert summary_box.is_checked() and page.locator('#ff76Trend').input_value()=='weekly'
 page.locator('#ff76PresetList').select_option('قالب قبل تغيير الأقسام')
 assert page.evaluate("JSON.stringify(a10Presets[0].sections)==='[\"items\"]' && a10Presets[0].trend==='daily'")
 # Apply the selected saved snapshot.
 page.locator('#ff76UsePreset').click()
 assert not summary_box.is_checked() and page.locator('#ff76Trend').input_value()=='daily'
 assert page.locator('#ff76Body [data-report-section=items]').count()==1
 print('PASS F11 checkbox feedback, delayed readback and saved snapshot restore',flush=True)
 print('PASS F11 pending grant lock and unsaved preset edits',flush=True)
 # Administrative approval: keep report scope identical and test exact readback.
 for field in ('ff76Driver','ffA10Staff','ffA10Area','ffA10Item','ffA10Status'):page.locator('#'+field).select_option('')
 page.locator('#ff76Run').click();page.locator('#ff76ApprovalBox').wait_for()
 for mode in ('approval_total_drift','approval_section_drift','approval_item_drift','approval_false','approval_missing','approval_time_drift','approval_invalid_time','approval_stale_read','approval_before_verify',''):
  page.evaluate("(mode)=>window.a10MutationCase=mode",mode)
  page.locator('#ff76ManagerName').fill('QA manager');page.locator('#ff76ManagerNotes').fill('QA notes');page.locator('#ff76SaveApproval').click()
  if mode:
   page.wait_for_function("document.getElementById('ff76Status').textContent.includes('تعذر تأكيد الاعتماد') || document.getElementById('ff76ApprovalStatus').textContent.includes('بعد التحقق من إعادة القراءة')")
   assert 'تعذر تأكيد الاعتماد' in page.locator('#ff76Status').inner_text(),mode
   assert page.locator('#ff76ApprovalBox').is_hidden()
   page.evaluate("window.a10Approval=null;window.a10MutationCase=''")
   page.locator('#ff76Run').click();page.locator('#ff76ApprovalBox').wait_for()
  else:
   page.wait_for_function("document.getElementById('ff76ApprovalStatus').textContent.includes('بعد التحقق من إعادة القراءة')")
   assert page.evaluate("window.a10Approval.manager_notes==='QA notes'")
 print('PASS F11 explicit approval/grant acknowledgement and exact grant/preset/approval readback',flush=True)
 # Restore the original scoped items selection for export tests.
 for field,val in [('ff76Driver','d1'),('ffA10Staff','s1'),('ffA10Area','منطقة اختبار'),('ffA10Item','صنف اختبار'),('ffA10Status','delivered')]:page.locator('#'+field).select_option(val)
 page.locator('#ff76Run').click();page.locator('#ff76Body [data-report-section=items]').wait_for()
 assert page.locator('#ff76Body [data-report-section]').count()==1

 with page.expect_download(timeout=30000) as d:page.locator('#ff76CSV').click()
 d.value.save_as(out/"report.csv")
 csv=(out/"report.csv").read_text(encoding="utf-8-sig")
 assert "'=HYPERLINK" in csv and "PRIVATE-QA" not in csv and "تحصيل مثبت" not in csv
 # Native Excel opens as an actual OOXML ZIP, with RTL and no formulas.
 with page.expect_download(timeout=30000) as x:page.locator('#ff76Excel').click()
 assert x.value.suggested_filename.endswith('.xlsx')
 x.value.save_as(out/'report.xlsx')
 from zipfile import ZipFile
 from xml.etree import ElementTree as ET
 with ZipFile(out/'report.xlsx') as z:
  assert z.testzip() is None
  xml=z.read('xl/worksheets/sheet1.xml')
  ns={'m':'http://schemas.openxmlformats.org/spreadsheetml/2006/main'}
  worksheet=ET.fromstring(xml)
  assert worksheet.find('m:sheetViews/m:sheetView',ns).attrib['rightToLeft']=='1'
  assert not worksheet.findall('.//m:f',ns)
  values=[v.text or '' for v in worksheet.findall('.//m:t',ns)]
  assert '=HYPERLINK("bad")' in values and not any('PRIVATE-QA' in v or 'تحصيل مثبت' in v for v in values)
  assert any('صنف' in v or 'أصناف' in v for v in values)
 # Parse the actual workbook with an independent spreadsheet reader.
 from openpyxl import load_workbook
 wb=load_workbook(out/'report.xlsx',data_only=False)
 assert wb.active.sheet_view.rightToLeft is True
 assert all(c.data_type!='f' for row in wb.active.iter_rows() for c in row)
 wb.close()
 print('PASS STEP10 XLSX: ZIP CRC, independent workbook reader, RTL, literal formula-like text and section isolation',flush=True)

 with page.expect_download(timeout=90000) as d:page.locator('#ff76Download').click()
 d.value.save_as(out/"report.pdf")
 print("PDF bytes:",(out/"report.pdf").stat().st_size,flush=True)
 assert (out/"report.pdf").read_bytes().startswith(b"%PDF")
 run(["pdftoppm","-f","1","-l","1","-scale-to","800","-png",str(out/"report.pdf"),str(out/"render")],check=True)
 from PIL import Image
 im=Image.open(out/"render-1.png").convert("L")
 assert im.getextrema()[0]<100 and sum(1 for p in im.getdata() if p<200)>500,"PDF is visually blank"
 # Exercise the shared institutional renderer with the real pinned library,
 # long rows, multiple pages and a revoked rendering callback (synthetic rows only).
 import base64
 shared=page.evaluate("""async()=>{const rows=[['المؤشر','القيمة','النطاق','المصدر','وقت القراءة UTC','الفترة'],...Array.from({length:38},(_,i)=>['مراجعة رقم '+i+' — بيانات اختبار طويلة لمطابقة قيود التقرير','9007199254740993.01','cairo','A08 / test fixture','2026-12-03T08:00:00Z','الفترة التجريبية '+i])];const blob=await window.ff360ReportPDF(rows,'تقرير مؤسسي تجريبي',()=>true);return await new Promise(resolve=>{const r=new FileReader();r.onload=()=>resolve(r.result.split(',')[1]);r.readAsDataURL(blob)})}""")
 (out/'institutional.pdf').write_bytes(base64.b64decode(shared))
 assert (out/'institutional.pdf').read_bytes().startswith(b'%PDF')
 from subprocess import check_output
 import re
 count=int(re.search(r'Pages:\s+(\d+)',check_output(['pdfinfo',str(out/'institutional.pdf')],text=True)).group(1))
 assert count>1
 run(['pdftoppm','-scale-to','700','-png',str(out/'institutional.pdf'),str(out/'institutional-render')],check=True)
 images=list(out.glob('institutional-render-*.png'));assert len(images)==count
 for path in images:
  im=Image.open(path).convert('L');assert im.getextrema()[0]<100 and sum(1 for px in im.getdata() if px<200)>500
 assert page.evaluate("""async()=>{let n=0;try{await window.ff360ReportPDF([['مؤشر','قيمة'],['أ','1'],['ب','2']],'اختبار',()=>++n<3);return false}catch{return !document.querySelector('[data-ff360-pdf-layer]')}}""")
 # Concurrent requests must not steal the active render layer or produce a second file.
 assert page.evaluate("""async()=>{const rows=[['مؤشر','قيمة'],['أ','1'],['ب','2']];const first=window.ff360ReportPDF(rows,'الأول',()=>true);let rejected=false;try{await window.ff360ReportPDF(rows,'الثاني',()=>true)}catch(e){rejected=String(e.message).includes('قيد الإنشاء')}const blob=await first;return rejected&&await blob.slice(0,4).text()==='%PDF'&&!document.querySelector('[data-ff360-pdf-layer]')}""")
 # The lease is released after denied work, and the next valid render succeeds.
 assert page.evaluate("""async()=>{const blob=await window.ff360ReportPDF([['مؤشر','قيمة'],['أ','1']],'استعادة',()=>true);return await blob.slice(0,4).text()==='%PDF'&&!document.querySelector('[data-ff360-pdf-layer]')}""")
 print('PASS shared institutional PDF: real multi-page nonblank RTL output, exclusive render lease and revoked render cleanup',flush=True)
 # Exercise the actual preview and sharing code; the OS share boundary is a
 # deterministic stub, not a claim of delivery to a real external recipient.
 page.locator('#ff76Share').click()
 page.locator('#ff76PdfDialog').wait_for(state='visible',timeout=90000)
 page.locator('#ff76DlgShare').click()
 page.wait_for_function("()=>window.a10Shared.length===1")
 assert page.evaluate("window.a10Shared[0].header")=='%PDF'
 assert page.evaluate("window.a10Shared[0].type")=='application/pdf'
 # Revocation of detail ownership can occur even when role/branch hash is unchanged.
 page.evaluate("window.a10DetailsChanged=true")
 page.locator('#ff76DlgShare').click()
 page.wait_for_function("()=>document.querySelector('#ff76Body').textContent===''")
 assert page.evaluate("window.a10Shared.length") == 1
 assert page.locator('#ff76Excel').is_disabled()
 page.evaluate("window.a10DetailsChanged=false")
 page.locator('#ff76Run').click()
 page.locator('#ff76Body [data-report-section=items]').wait_for()
 print('PASS STEP10 PDF preview and share, revoked detail blocks stale file even with unchanged access key',flush=True)

 page.evaluate("window.a10Approval=null")
 page.locator('#ff76Run').click();page.locator('#ff76Body [data-report-section=items]').wait_for()
 for mode in ('same_instant','later_stamp'):
  page.evaluate("mode=>window.a10SourceDrift=mode",mode)
  with page.expect_download(timeout=30000) as fresh:page.locator('#ff76CSV').click()
  assert fresh.value.suggested_filename.endswith('.csv')
 page.evaluate("window.a10SourceDrift=''")
 # A rejected obsolete verification cannot overwrite the newer same-user report status.
 for button in ('ff76CSV','ff76Excel'):
  page.evaluate("""()=>{
   const original=rpc;window.oldExportReject=null;window.oldExportOriginal=original;
   rpc=async(name,args)=>{if(name==='ff_a10_reporting_center'&&!window.oldExportReject)return new Promise((_,reject)=>{window.oldExportReject=reject});return original(name,args)};
  }""")
  page.locator('#'+button).click()
  page.wait_for_function("typeof window.oldExportReject==='function'")
  page.evaluate("()=>{rpc=oldExportOriginal}")
  page.locator('#ff76Run').click();page.locator('#ff76Body [data-report-section=items]').wait_for()
  page.wait_for_function("()=>!document.querySelector('#ff76Run').disabled")
  status=page.locator('#ff76Status').inner_text()
  page.evaluate("()=>oldExportReject(Error('obsolete verification fixture'))")
  page.wait_for_timeout(150)
  assert page.locator('#ff76Status').inner_text()==status and not page.locator('#ff76CSV').is_disabled()
 print('PASS F11 obsolete export response leaves the current report status intact',flush=True)
 # A stable access key does not establish that the exported report values are current.
 for source,button in [('older_stamp','ff76CSV'),('older_stamp','ff76Excel'),('older_stamp','ff76Preview'),('items','ff76CSV'),('totals','ff76Excel'),('branch_rows','ff76Download'),('offer_performance','ff76Preview'),('days','ff76CSV'),('closed_duration','ff76Excel'),('scope_echo','ff76CSV'),('partial_flag','ff76Excel'),('invalid_stamp','ff76Preview'),('missing_stamp','ff76CSV'),('missing_scope','ff76Download'),('calendar_stamp','ff76CSV'),('rollover_stamp','ff76Excel')]:
  downloads=[];listener=lambda d:downloads.append(d.suggested_filename);page.on('download',listener)
  page.evaluate("source=>window.a10SourceDrift=source",source)
  page.locator('#'+button).click()
  page.wait_for_function("()=>document.querySelector('#ff76Body').textContent===''")
  assert not downloads and page.locator('#ff76Excel').is_disabled() and page.locator('#ff76PdfDialog').is_hidden()
  assert any(msg in page.locator('#ff76Status').inner_text() for msg in ('أعد إعداد التقرير','أعد إعداده'))
  page.remove_listener('download',listener)
  page.evaluate("window.a10SourceDrift=''")
  page.locator('#ff76Run').click();page.locator('#ff76Body [data-report-section=items]').wait_for()
 print('PASS F11 changed item, aggregate, branch, offer and trend evidence blocks stale CSV/XLSX/PDF without role change',flush=True)

 # A changed running timer alone is permitted for the dated snapshot, not a closed measurement.
 page.evaluate("window.a10SourceDrift='open_duration'")
 with page.expect_download(timeout=30000) as timer_csv:page.locator('#ff76CSV').click()
 assert timer_csv.value.suggested_filename.endswith('.csv')
 for source in ('scope_echo','partial_flag','invalid_stamp','missing_stamp','missing_scope','calendar_stamp','rollover_stamp'):
  page.evaluate("source=>window.a10SourceDrift=source",source)
  page.locator('#ff76Run').click()
  page.wait_for_function("()=>document.querySelector('#ff76Status').textContent.includes('لا تطابق الفترة أو النطاق')")
  assert page.locator('#ff76Excel').is_disabled() and page.locator('#ff76Body').inner_text()==''
  page.evaluate("window.a10SourceDrift=''")
  page.locator('#ff76Run').click();page.locator('#ff76Body [data-report-section=items]').wait_for()
 print('PASS F11 strict report scope, partial-filter evidence, source timestamp and recorded versus live timer evidence',flush=True)
 page.evaluate("window.a10Revoked=true")
 page.locator('#ff76CSV').click()
 page.wait_for_function("()=>document.querySelector('#ff76Body').textContent===''",timeout=20000)
 assert page.locator('#ff76Download').is_disabled() and page.locator('#ff76Excel').is_disabled()
 # A refreshed report has its own auxiliary control state, including same-user resets.
 page.evaluate("""()=>{
   window.a10Revoked=false;const previous=rpc;window.auxPending=[];
   rpc=async(name,args)=>['ff_a10_report_grants','ff_report_preset_list'].includes(name)?new Promise(resolve=>auxPending.push({name,resolve})):previous(name,args);
   window.auxOriginal=previous;
   window.dispatchEvent(new Event('ff-luxe-session-reset'));window.ff76OpenReports();
 }""")
 page.wait_for_function("auxPending.length===2")
 assert page.locator('#ffA10GrantSave').is_disabled() and page.locator('#ff76SavePreset').is_disabled() and page.locator('#ff76UsePreset').is_disabled()
 assert page.locator('#ffA10GrantUser option').count()==1 and page.locator('#ff76PresetList option').count()==1
 assert page.locator('#ff76PresetName').input_value()==''
 page.evaluate("""()=>{window.dispatchEvent(new Event('ff-luxe-session-reset'));rpc=auxOriginal;window.ff76OpenReports()}""")
 page.locator('#ff76Body [data-report-section=finance]').wait_for(state='attached')
 # Lifecycle assertion only; the earlier real navigation checks retain visibility coverage.
 page.wait_for_function("!document.getElementById('ffA10GrantSave').disabled&&!document.getElementById('ff76SavePreset').disabled")
 page.evaluate("""()=>{for(const entry of auxPending)entry.resolve(entry.name==='ff_a10_report_grants'?{accounts:[{id:'obsolete',name:'obsolete fixture'}],grants:[]}:[{title:'obsolete fixture',sections:['items'],trend:'daily'}])}""")
 page.wait_for_timeout(100)
 assert page.locator('#ffA10GrantUser option[value=obsolete]').count()==0 and page.locator('#ff76PresetList option[value="obsolete fixture"]').count()==0
 print('PASS F11 current report auxiliary controls, same-account reset and obsolete replies',flush=True)
 page.evaluate("()=>{window.a10Revoked=false;data.role='supervisor';user={id:'qa-supervisor'};window.dispatchEvent(new Event('ff-luxe-session-reset'));window.ff76OpenReports()}")
 page.locator('#ff76Body [data-report-section=items]').wait_for()
 assert page.locator('#ff76Body [data-report-section=finance]').count()==0 and page.locator('#ffA10Grants').is_hidden()
 assert "PRIVATE-QA" not in page.locator('#ff76Body').inner_text()
 for width in (320,390,768,1440):
  page.set_viewport_size({"width":width,"height":850})
  page.screenshot(path=out/f"report-{width}.png",animations="disabled")
 print("PASS A10 report filters, section delegation, scoped output, CSV injection protection, real nonblank PDF, authorization revocation and mobile widths",flush=True)
 ctx.close();browser.close()
server.shutdown()
