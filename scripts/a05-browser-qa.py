"""A05 browser acceptance, real Chrome with isolated mock RPCs. No production writes."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from playwright.sync_api import sync_playwright
root=Path(__file__).resolve().parents[1]
server=ThreadingHTTPServer(("127.0.0.1",0),partial(SimpleHTTPRequestHandler,directory=root))
Thread(target=server.serve_forever,daemon=True).start()
origin=f"http://127.0.0.1:{server.server_port}/"
fixture="""async () => {
 document.body.dataset.access='staff';document.body.classList.remove('ff-booting');
 document.getElementById('loginOverlay').classList.add('hidden');
 user={id:'qa-manager'};selfPermissions={create_order:true,edit_order:true,manage_branches:true};
 data={role:'manager',branches:[{id:'b1',name:'القاهرة',code:'cairo'},{id:'b2',name:'سام مول',code:'sam_mall'}],orders:[],drivers:[],offers:[]};
 window.__hours={b1:Array.from({length:7},(_,i)=>({day_of_week:i,opens_at:"09:00:00",closes_at:"22:00:00",closed:false,effective_at:"2026-01-01T00:00:00Z",source:"QA",reason:"Fixture"})),b2:[]};
 window.__calls=[];rpc=async(name,args={})=>{
 window.__calls.push({name,args});
 if(name==='ff38_admin_staff_list')return [{user_id:'one',name:'أحمد محمد',role:'cashier',active:true,branches:['b1']},{user_id:'two',name:'سالم علي',role:'driver',active:false,branches:['b2']}];
 if(name==='ff_a05_branch_policy')return {can_write:true,hours:window.__hours[args.p_branch]||[],tariffs:[],hour_history:[],tariff_history:[]};
 if(name==='ff_a05_area_fee_hint')return {approved:{fee:500,effective_at:new Date().toISOString(),source:'QA'},history:[]};
 if(name==='ff_a05_set_area_tariff')return {saved:true};
 return [];
 };
 draw();document.getElementById('staffAdminCard').hidden=false;
 await loadStaffAdmin();
}"""
try:
 with sync_playwright() as pw:
  browser=pw.chromium.launch(channel="chrome")
  for width in (390,1280):
   ctx=browser.new_context(viewport={"width":width,"height":900},is_mobile=width<850,service_workers="block")
   ctx.route("**/*",lambda route:route.continue_() if route.request.url.startswith(origin) else route.abort())
   page=ctx.new_page();page.goto(origin,wait_until="load");page.evaluate(fixture)
   assert page.locator("[data-ff-a05-staff]").count()==2
   page.locator("#ffA05StaffSearch").evaluate("(e)=>{e.value='أحمد';e.dispatchEvent(new Event('input'))}")
   assert page.locator("[data-ff-a05-staff]:not([hidden])").count()==1
   page.locator("#ffA05StaffSearch").evaluate("(e)=>{e.value='';e.dispatchEvent(new Event('input'))}")
   page.locator("#ffA05StaffActive").evaluate("(e)=>{e.value='false';e.dispatchEvent(new Event('change'))}")
   assert "سالم" in page.locator("[data-ff-a05-staff]:not([hidden])").inner_text()
   assert page.evaluate("""()=>{const e=document.querySelector('#newBranch');e.value='b2';e.dispatchEvent(new Event('change',{bubbles:true}));const node=e.options[0];fillBranchSelects();return e.value==='b2'&&e.options[0]===node}""")
   page.evaluate("""()=>{document.querySelector('#newFee').value='321';const a=document.querySelector('#newArea');a.value='QA area';a.dispatchEvent(new Event('input'));}""")
   page.wait_for_function("document.getElementById('ffA05FeeHint').textContent.includes('500')")
   assert page.locator("#newFee").input_value()=="321"
   page.locator("#ffA05FeeHint button").evaluate("(e)=>e.click()")
   assert page.locator("#newFee").input_value()=="500"
   page.wait_for_function("!document.querySelector('#ffA05BranchCard').classList.contains('hidden')")
   page.locator("#ffA05BranchPolicyBtn").evaluate("(e)=>e.click()")
   page.wait_for_function("!document.getElementById('ffA05PolicyWrite').hidden")
   current=page.locator("#ffA05PolicyCurrent")
   assert "الأيام المسجلة: 0 من 7" in current.inner_text()
   assert "عدم التسجيل لا يعني الإغلاق" in current.inner_text()
   page.evaluate("""()=>{window.__hours.b2=[{day_of_week:0,opens_at:"09:00:00",closes_at:"01:00:00",closed:false,effective_at:"2026-01-01T00:00:00Z",source:"QA",reason:"Fixture"},{day_of_week:5,closed:true,effective_at:"2026-01-01T00:00:00Z",source:"QA",reason:"Fixture"}];document.getElementById('ffA05PolicyBranch').dispatchEvent(new Event('change'))}""")
   page.wait_for_function("document.getElementById('ffA05PolicyCurrent').textContent.includes('2 من 7')")
   assert "01:00 (اليوم التالي)" in current.inner_text()
   assert "الجمعة — مغلق" in current.inner_text()
   assert "الأيام غير المسجلة: الاثنين، الثلاثاء، الأربعاء، الخميس، السبت" in current.inner_text()
   page.locator("#ffA05PolicyBranch").select_option("b1")
   page.wait_for_function("document.getElementById('ffA05PolicyCurrent').textContent.includes('7 من 7')")
   assert "الأيام غير المسجلة" not in current.inner_text()
   assert "اليوم التالي" not in current.inner_text()
   page.locator("#ffA05PolicyBranch").select_option("b2")
   page.wait_for_function("document.getElementById('ffA05PolicyCurrent').textContent.includes('2 من 7')")
   assert not any(c["name"]=="ff_a05_set_branch_hours" for c in page.evaluate("window.__calls"))
   page.locator("#ffA05Area").fill("QA area");page.locator("#ffA05Tariff").fill("700");page.locator("#ffA05Reason").fill("QA reason")
   page.locator("#ffA05SaveTariff").click()
   page.wait_for_function("window.__calls.some(c=>c.name==='ff_a05_set_area_tariff'&&c.args.p_fee===700&&c.args.p_branch==='b2')")
   page.locator("#ffA05Close").click()
   page.evaluate("window.dispatchEvent(new Event('ff-luxe-session-reset'))")
   assert page.locator("#staffAdminList").inner_text()==""
   assert not page.locator("#ffA05BranchDialog").is_visible()
   print(f"PASS A05 Chrome {width}: staff filters, stable branch options, fee not overwritten, explicit tariff save, logout cleanup",flush=True)
   ctx.close()
  browser.close()


finally: pass

# STEP09 / FIX-16: actual independent Chrome contexts share an isolated RPC
# fixture; no production order is written. Test the real snapshot/reload and
# rendering paths against a change generated by another session, not draw()
# alone. Database persistence and rollback are separately proven by SQL QA.
def check_step09():
 from copy import deepcopy
 from ast import parse,literal_eval
 fixture_path=root/'scripts/a02-order-draft-qa.py'
 base_fixture=next(literal_eval(n.value) for n in parse(fixture_path.read_text()).body if isinstance(n,__import__('ast').Assign) and any(isinstance(t,__import__('ast').Name) and t.id=='fixture' for t in n.targets))
 branches=[{"id":"fixture-cairo","name":"القاهرة","code":"cairo"},{"id":"fixture-sam","name":"سام مول","code":"sam_mall"},{"id":"fixture-khamseen","name":"الخمسين","code":"khamseen"}]
 menu=[{"id":"chicken","name":"تشكن فرايز","price":1500,"active":True,"parser_aliases":["تشكن"]},{"id":"burger","name":"سماش برجر دبل أسمر","price":2000,"active":True,"parser_aliases":["برجر اسمر دبل"]}]
 permissions={"create_order":True,"edit_order":True,"assign_driver":True}
 def make_order(id,number,branch,items=None):
  return {"id":id,"number":number,"branch_id":branch,"status":"assigned","phase":"assigned","cashier_stage":"waiting","driver_id":"d1","driver_name":"موصل اختبار","phone":"700000000","area":"QA area","customer_name":"عميل اختبار","items":items or [{"name":"تشكن فرايز","qty":1,"price":1500}],"total":1500}
 for width in (390,1280):
  orders=[make_order("qa-existing",900001,branches[0]["id"])]
  writes=[]
  snapshot=lambda:{"role":"customer_service","branches":deepcopy(branches),"orders":deepcopy(orders),"drivers":[{"id":"d1","name":"موصل اختبار","branch_id":branches[0]["id"],"state":"ready","connected":True}],"offers":[]}
  def shared_rpc(name,args):
   if name=="ff49_snapshot":return snapshot()
   if name=="ff49_catalog":return menu
   if name=="ff38_my_permissions":return permissions
   if name=="ff39_inbox":return {"items":[],"unread_count":0,"pending_ack_count":0}
   if name=="ff_luxe_dispatch_preview":return {"state":"waiting"}
   if name=="ff27_submit":
    inp=args["p_input"];assert args["p_kind"]=="delivery"
    assert inp["p_branch"] in [b["id"] for b in branches]
    assert inp["p_items"][0]["qty"]==2
    writes.append(deepcopy(args));number=900001+len(writes)
    order_id="00000000-0000-4000-8000-"+f"{number:012d}"
    orders.append(make_order(order_id,number,inp["p_branch"],inp["p_items"]))
    return {"order_id":order_id,"order_number":number,"dispatch":{"state":"queued"}}
   return []
  with sync_playwright() as pw:
   browser=pw.chromium.launch(channel="chrome")
   def session(actor):
    ctx=browser.new_context(viewport={"width":width,"height":900},is_mobile=width<850,service_workers="block")
    ctx.route("**/*",lambda route:route.continue_() if route.request.url.startswith(origin) else route.abort())
    page=ctx.new_page()
    page.expose_function("qaSharedRPC",shared_rpc)
    page.goto(origin,wait_until="load")
    page.wait_for_function("typeof window.ffLuxeOrderText?.appendText==='function'")
    # A02 now accepts canonical catalog rows as a fixture argument.
    # Load them through the shared mock RPC after changing the actor;
    # never mark an empty/stale catalog fresh for a new session.
    page.evaluate(base_fixture,menu)
    page.evaluate("""async actor=>{
      user={id:actor};selfPermissions={create_order:true,edit_order:true,assign_driver:true};
      client={channel:()=>({on(){return this},subscribe(){return this}}),removeChannel:async()=>{}};
      rpc=async(name,args={})=>window.qaSharedRPC(name,args);
      ff49Catalog=[];ff49CatalogActor='';ff49CatalogAt=0;ff49CatalogLoad=null;
      if(!await ff49LoadCatalog())throw Error('QA catalog not loaded');
      await reload(true);
    }""",actor)
    page.wait_for_function("()=>data?.orders?.length===1 && ff49Catalog.some(x=>x.id==='chicken')")
    assert page.evaluate("()=>ff49ParseItemsAndNotes('2 تشكن بدون شطة').items[0].qty===2")
    return ctx,page
   ca,a=session("step09-cs-a");cb,b=session("step09-cs-b")
   # New order draft: preserve value, selection, focused node, selected branch
   # and manual fee while session B creates an order in another branch.
   a.evaluate("""()=>{const e=document.querySelector('#newItems');e.value='1 تشكن بدون شطة\\nملاحظة: اتصل';e.dispatchEvent(new Event('input',{bubbles:true}));document.querySelector('#newFee').value='321';e.focus();e.setSelectionRange(3,8);window.qaDraftNode=e;}""")
   before=a.evaluate("""()=>({value:qaDraftNode.value,start:qaDraftNode.selectionStart,end:qaDraftNode.selectionEnd,branch:document.querySelector('#newBranch').value,fee:document.querySelector('#newFee').value,focus:document.activeElement===qaDraftNode})""")
   assert before["focus"],before
   def submit(branch):
    b.evaluate("""async branch=>{
      const sel=document.querySelector('#newBranch');sel.value=branch;sel.dispatchEvent(new Event('change',{bubbles:true}));
      document.querySelector('#newPhone').value='700000001';
      document.querySelector('#newArea').value='QA area';
      document.querySelector('#newFee').value='500';
      document.querySelector('#newItems').value='2 تشكن بدون شطة';
      await ff49SaveDelivery(ff49DeliveryInput(ff49ParseItemsAndNotes(document.querySelector('#newItems').value)));
    }""",branch)
   submit(branches[1]["id"])
   assert len(writes)==1 and writes[-1]["p_input"]["p_branch"]==branches[1]["id"],writes
   a.evaluate("()=>reload(true)")
   a.wait_for_function("()=>data.orders.length===2")
   assert a.evaluate("""()=>({value:qaDraftNode.value,start:qaDraftNode.selectionStart,end:qaDraftNode.selectionEnd,branch:document.querySelector('#newBranch').value,fee:document.querySelector('#newFee').value,focus:document.activeElement===qaDraftNode})""")==before
   assert a.evaluate("()=>document.querySelector('#newItems')===qaDraftNode")
   assert "900002" in a.locator("#staffOrders").inner_text()
   # An existing addition editor must preserve the very same textarea and
   # cursor during a second incoming order (different branch again).
   # Navigate through the real order route, expanding its collapsed section,
   # before opening the addition form. A hidden textarea cannot receive focus.
   a.locator('[data-ffx-nav="orders"]').first.evaluate("(e)=>e.click()")
   a.locator('[data-open-addition="qa-existing"]').click()
   a.locator('#additionItemsInput').wait_for(state="visible")
   a.evaluate("""()=>{const e=document.querySelector('#additionItemsInput');e.value='1 تشكن بدون شطة\\nملاحظة: إضافة';e.dispatchEvent(new Event('input',{bubbles:true}));e.focus();e.setSelectionRange(2,7);window.qaAdditionNode=e;}""")
   addition_before=a.evaluate("""()=>({value:qaAdditionNode.value,start:qaAdditionNode.selectionStart,end:qaAdditionNode.selectionEnd,focus:document.activeElement===qaAdditionNode})""")
   assert addition_before["focus"],addition_before
   submit(branches[2]["id"])
   assert len(writes)==2 and writes[-1]["p_input"]["p_branch"]==branches[2]["id"],writes
   a.evaluate("()=>reload(true)")
   a.wait_for_function("()=>data.orders.length===3")
   assert a.evaluate("()=>document.querySelector('#additionItemsInput')===qaAdditionNode")
   assert a.evaluate("""()=>({value:qaAdditionNode.value,start:qaAdditionNode.selectionStart,end:qaAdditionNode.selectionEnd,focus:document.activeElement===qaAdditionNode})""")==addition_before
   assert "900003" in a.locator("#staffOrders").inner_text()
   assert len({w["p_request"] for w in writes})==2
   print(f"PASS STEP09 FIX-16 Chrome {width}: two independent contexts; new orders in two branches; same draft/selection/fee/focus and same addition textarea/selection after actual reload; unique requests",flush=True)
   ca.close();cb.close();browser.close()


# A05 / FIX-14: browser contract for the public form. A separate Node test
# executes the actual Edge handler; this scenario deliberately mocks HTTP.
def check_public_onboarding():
 receipt="a"*64
 with sync_playwright() as pw:
  browser=pw.chromium.launch(channel="chrome")
  for width in (390,1280):
   ctx=browser.new_context(viewport={"width":width,"height":900},is_mobile=width<850,service_workers="block")
   calls=[]
   def route_onboarding(route):
    req=route.request
    if req.url.startswith(origin):
     route.continue_()
    elif req.url=="https://api.freshfriesz.com/functions/v1/ff61-employees":
     headers={"access-control-allow-origin":"*","access-control-allow-methods":"POST, OPTIONS","access-control-allow-headers":"apikey, content-type, authorization"}
     if req.method=="OPTIONS":
      route.fulfill(status=204,headers=headers)
      return
     assert req.method=="POST"
     body=req.post_data_json
     calls.append({"body":body,"authorized":"authorization" in req.headers})
     if body["action"]=="submit":
      if len(body["application"]["full_name"].strip().split())<2:
       result,status={"error":"أدخل اسمك الثنائي على الأقل"},400
      else:
       result,status={"ok":True,"application_id":receipt},201
     elif body["action"]=="status" and body["application_id"]==receipt:
      result,status={"ok":True,"status":"pending"},200
     else:
      result,status={"error":"unexpected fixture call"},400
     route.fulfill(status=status,headers=headers,json=result)
    else:
     route.abort()
   ctx.route("**/*",route_onboarding)
   page=ctx.new_page();page.goto(origin,wait_until="load")
   # Keep the fixture in the anonymous login view, with external libraries blocked.
   page.evaluate("""()=>{document.body.dataset.access='locked';document.body.classList.remove('ff-booting');document.getElementById('loginOverlay').classList.remove('hidden')}""")
   page.locator("#ff61ApplyToggle").click()
   form=page.locator("#ff61ApplyForm")
   assert form.is_visible()
   for name,value in {"full_name":"اسم تجريبي","phone":"700000000","qualification":"اختبار","address":"عنوان اصطناعي","age_years":"25"}.items():
    form.locator(f'[name="{name}"]').fill(value)
   form.locator('[name="marital_status"]').select_option("prefer_not_say")
   form.locator('[name="requested_role"]').select_option("cashier")
   assert page.locator("#ff61Consent").evaluate("e=>e.validity.valueMissing")
   page.locator("#ff61ApplySend").click()
   assert len(calls)==0,"missing consent must not submit"
   page.locator("#ff61Consent").check()
   name_input=form.locator('[name="full_name"]')
   name_input.fill("اختبار")
   assert name_input.evaluate("e=>e.validity.customError")
   assert "الاسم الثنائي" in name_input.evaluate("e=>e.validationMessage")
   page.locator("#ff61ApplySend").click()
   assert len(calls)==0,"single-word name must not reach network"
   assert name_input.input_value()=="اختبار"
   assert not page.locator("#ff61ApplySend").is_disabled()
   name_input.fill("اسم تجريبي")
   assert form.evaluate("f=>f.checkValidity()"),form.evaluate("f=>Array.from(f.elements).filter(e=>e.validity&&!e.validity.valid).map(e=>[e.name,e.validationMessage])")
   page.locator("#ff61ApplySend").click()
   page.wait_for_function("document.querySelector('#ff61ApplyInfo input')?.value==='a'.repeat(64)")
   assert form.locator('[name="full_name"]').input_value()==""
   assert page.locator("#ff61TrackCode").input_value()==receipt
   assert not page.locator("#ff61Consent").is_checked()
   page.locator("#ff61StatusToggle").click()
   assert not form.is_visible()
   page.locator("#ff61TrackSend").click()
   page.wait_for_function("document.getElementById('ff61TrackInfo').textContent.includes('قيد المراجعة')")
   assert [c["body"]["action"] for c in calls]==["submit","status"]
   assert all(not c["authorized"] for c in calls)
   assert calls[0]["body"]["application"]["full_name"]=="اسم تجريبي"
   assert calls[0]["body"]["application"]["privacy_agreement"] is True
   assert calls[1]["body"]["application_id"]==receipt
   assert page.locator("#loginOverlay").is_visible()
   print(f"PASS A05 onboarding Chrome {width}: consent gate, single-word client denial, two-word submission, pending tracking, no login/approval call",flush=True)
   ctx.close()
  browser.close()

try:
 check_step09()
 check_public_onboarding()
finally: server.shutdown()
