"""FIX-08 regression: real deployed source fragments in isolated Chrome.
Synthetic catalog and RPC responses; no production credentials/network.
"""
from pathlib import Path
import re
from playwright.sync_api import sync_playwright

root=Path(__file__).resolve().parents[1]
html=(root/'index.html').read_text(encoding='utf-8')
def section(start,end):
    i=html.index(start)
    return html[i:html.index(end,i)]
parser=section('const ff49NormalizeInput=', '// Prevent older create callback')
cards=section('function additionsFor(order)', 'function drawMetrics()')
item_lines=section('function itemLines(order)', 'function rejectAllowed(id)')
staff=section('function drawOrders()', 'function drawCashier()')
cashier=section('function drawCashier()', 'function ffA05SyncBranchOptions(')
driver=section('function drawDriver()', 'function drawRoster()')
review=re.search(r'<script id="ff75-unified-parser-ux">(.*?)</script>',html,re.S).group(1)
clicks=section("document.addEventListener('click',async ev=>{let b=ev.target.closest('button[data-auto]", 'initialize().catch')
operational_ack=section('// D129: positive server acknowledgement', 'function ff49ReserveStages')
action_failure=section('// Arabic database messages stay as they are.', 'function branchName(id)')
late_save=section("$('ff52LateSave').onclick=async()=>{", 'function ff52RouteSelections()')
menu=(root/'scripts/luxe-unified-order-inputs-20261123.js').read_text(encoding='utf-8')
photo=(root/'scripts/luxe-shared-photo-menu-20261123.js').read_text(encoding='utf-8')
fixture="""
var ff28Epoch=1;var user={id:'cs-fixture'},activeAdditionForm='a',additionDraft='',additionReady=true,additionData=[],lastOfferKey='',rejectPermissionReady=false,ff52LateOrderId='b';
var $=id=>document.getElementById(id),esc=x=>String(x??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
var amount=x=>String(x),time=x=>String(x),branchName=x=>x,driverName=x=>x,canAction=()=>true;
var phaseNames={},cashierNames={},presenceNames={},ffLuxeAssignmentPanel=()=>'',ffLuxeOrderStaffMeta=()=>'',ffLuxeDial=()=>'',ff27DriverCall=()=>'',rejectControl=()=>'',ding=()=>{},notify=()=>{},toast=m=>window.lastToast=m,confirm=()=>true;
var ff49CatalogAt=0,ff49CatalogActor='',ff49Catalog=[{id:'chicken',name:'تشكن فرايز',price:1500,category:'وجبات',active:true,parser_aliases:['تشكن']},{id:'cheese',name:'جبن شيدر وذرة',price:300,category:'سمبوسة',active:true,parser_aliases:['جبن ذرة']}];
var data={role:'customer_service',orders:[{id:'a',number:1,driver_id:'driver',status:'sent',phase:'assigned',cashier_stage:'ready',total:2000,delivery_fee:500,branch_id:'cairo'},{id:'b',number:2,driver_id:'driver',status:'sent',phase:'on_way',cashier_stage:'handed_over',total:2500,delivery_fee:500,branch_id:'cairo'}],offers:[]};
window.calls=[];
var catalogAvailable=true,ff49LoadCatalog=async()=>catalogAvailable;
var rpc=async(name,args)=>{if(name==='ff49_catalog')return ff49Catalog;window.calls.push({name,args});if(name==='ff52_late_addition_create')return {addition_id:'00000000-0000-4000-8000-000000000001',state:'awaiting_driver',amount:args.p_items.reduce((n,x)=>n+x.quantity*x.unit_price,0)};if(name==='ff52_regular_addition_create')return {addition_id:'00000000-0000-4000-8000-000000000002',status:'pending',amount:args.p_items.reduce((n,x)=>n+x.quantity*x.unit_price,0)};return {addition_id:'fixture'}};
var reload=async()=>{},ffOfferSecondsLeft=()=>0,rejectAllowed=()=>false;
$('ff52LateClose').onclick=()=>{ff52LateOrderId=null};
"""
with sync_playwright() as pw:
    browser=pw.chromium.launch(channel='chrome')
    for width in (390,1280):
        ctx=browser.new_context(viewport={'width':width,'height':850},service_workers='block')
        ctx.route('**/*',lambda route:route.abort())
        page=ctx.new_page()
        page.set_content('<div id="staffOrders"></div><div id="cashierOrders"></div><div id="offersCount"></div><div id="myPresence"></div><div id="driverOffers"></div><div id="driverTasks"></div><section id="ff52LatePanel"><textarea id="ff52LateItems"></textarea><div id="ff75LateReview"></div><button id="ff75LatePreview">معاينة</button><button id="ff52LateSave" hidden disabled>حفظ</button><button id="ff52LateClose">إغلاق</button></section>')
        for code in (fixture,action_failure,parser,item_lines,cards,staff,cashier,driver,review,clicks,operational_ack,late_save,photo):
            page.add_script_tag(content=code)
        # Issue #61 / FIX-08: exercise the actual item renderer, not an empty stub.
        # Distinguish current note, legacy fallback, no note, and order-level note.
        page.evaluate("""data.orders[0].items=[
          {qty:2,name:'synthetic item A',price:500,item_notes:'current note <b>literal</b>',notes:'unused legacy note'},
          {qty:1,name:'synthetic item B',price:300,notes:'legacy note only'},
          {qty:1,name:'synthetic item C',price:100}];
          data.orders[0].notes='separate order note'""")
        for role, renderer, panel in (
          ('manager','drawOrders','#staffOrders'),
          ('customer_service','drawOrders','#staffOrders'),
          ('supervisor','drawOrders','#staffOrders'),
          ('cashier','drawCashier','#cashierOrders'),
          ('driver','drawDriver','#driverTasks')):
            page.evaluate("([role,renderer])=>{data.role=role;window[renderer]()}",[role,renderer])
            box=page.locator(panel)
            note=box.locator('.note').filter(has_text='synthetic item A').first
            text=note.inner_text()
            assert 'current note <b>literal</b>' in text and 'legacy note only' in text,(role,text)
            assert 'unused legacy note' not in text and 'separate order note' not in text,(role,text)
            assert text.count('ملاحظة:')==2 and 'synthetic item C' in text,(role,text)
            assert '2 × synthetic item A' in text and '1000 ريال' in text,(role,text)
            assert note.locator('b').count()==0 and 'separate order note' in box.inner_text(),role
        assert page.evaluate('calls.length')==0
        page.evaluate("data.role='customer_service';delete data.orders[0].items;delete data.orders[0].notes;drawOrders()")
        page.add_script_tag(content=menu)
        regular=page.locator('#additionItemsInput')
        save=page.locator('[data-save-addition]')
        regular.fill('2 تشكن بدون شطة | 1600\nملاحظة: اتصال بالعميل')
        page.locator('[data-ff75-preview-addition]').click()
        page.wait_for_function("window.ff75AdditionReview?.items[0].quantity===2")
        assert save.is_enabled() and save.is_visible()
        assert 'بدون شطة' in page.locator('#ff75AdditionPreview').inner_text()
        page.evaluate("window.draftNode=document.querySelector('#additionItemsInput');drawOrders()")
        assert page.evaluate("draftNode===document.querySelector('#additionItemsInput')")
        assert save.is_enabled() and save.is_visible()
        # Open the real shared menu, survive refresh, edit quantity and use its canonical preview.
        regular.locator('xpath=following-sibling::div[contains(@class,"ff-unified-wrapper")]//button').first.click()
        page.get_by_role('button',name='زيادة تشكن فرايز',exact=True).wait_for()
        page.evaluate('drawOrders()')
        page.get_by_role('button',name='زيادة تشكن فرايز',exact=True).click()
        assert regular.input_value()=='2 تشكن بدون شطة | 1600\nملاحظة: اتصال بالعميل\n1 تشكن فرايز'
        page.locator('#ffUnifiedMenuUndo').click()
        assert regular.input_value()=='2 تشكن بدون شطة | 1600\nملاحظة: اتصال بالعميل'
        page.get_by_role('button',name='زيادة سطر 1 تشكن فرايز',exact=True).click()
        assert '3 تشكن بدون شطة | 1600' in regular.input_value()
        page.locator('#ffUnifiedMenuReview').click()
        page.wait_for_function("window.ff75AdditionReview?.items[0].quantity===3")
        assert save.is_enabled() and save.is_visible()
        assert page.evaluate("ff75AdditionReview.items[0].unit_price") == 1600
        assert page.evaluate("ff75AdditionReview.items[0].addition_notes") == 'اتصال بالعميل'
        regular.fill('1 تشكن\nرقم العميل: 700000000')
        page.locator('[data-ff75-preview-addition]').click()
        page.wait_for_function("document.querySelector('#ff75AdditionPreview').textContent.includes('بيانات الطلب الأصلي')")
        assert save.is_hidden() and page.evaluate('ff75AdditionReview===null')
        regular.fill('1 تشكن | 1600.001')
        page.locator('[data-ff75-preview-addition]').click()
        page.wait_for_function("document.querySelector('#ff75AdditionPreview').textContent.includes('بمنزلتين')")
        assert save.is_hidden() and page.evaluate('ff75AdditionReview===null')
        # No successful review when catalog read fails, even with an explicit price.
        page.evaluate('catalogAvailable=false')
        regular.fill('1 تشكن | 1600')
        page.locator('[data-ff75-preview-addition]').click()
        page.wait_for_function("document.querySelector('#ff75AdditionPreview').textContent.includes('تعذر تحميل المنيو')")
        assert save.is_hidden() and page.evaluate('ff75AdditionReview===null')
        page.evaluate('catalogAvailable=true')
        regular.fill('1 تشكن')
        page.locator('[data-ff75-preview-addition]').click()
        page.wait_for_function("ff75AdditionReview?.items[0].unit_price===1500")
        page.evaluate('ff49Catalog[0].price=1501')
        save.click()
        page.wait_for_function("lastToast.includes('تغيرت المعاينة')")
        assert page.evaluate("!calls.some(c=>c.name==='ff52_regular_addition_create') && ff75AdditionReview===null")
        page.evaluate('ff49Catalog[0].price=1500')
        regular.fill('1 تشكن')
        page.locator('[data-ff75-preview-addition]').click()
        page.wait_for_function("ff75AdditionReview?.items[0].unit_price===1500")
        page.evaluate("data.orders[0].branch_id='other'")
        save.click()
        page.wait_for_function("lastToast.includes('حلّل أصناف الإضافة')")
        assert page.evaluate("!calls.some(c=>c.name==='ff52_regular_addition_create')")
        page.evaluate("data.orders[0].branch_id='cairo'")
        regular.fill('3 تشكن بدون شطة | 1600\nملاحظة: اتصال بالعميل')
        page.locator('[data-ff75-preview-addition]').click()
        page.wait_for_function("window.ff75AdditionReview?.items[0].quantity===3")
        save.click()
        page.wait_for_function("calls.some(c=>c.name==='ff52_regular_addition_create')")
        result=page.evaluate("calls.find(c=>c.name==='ff52_regular_addition_create').args")
        assert result=={'p_order':'a','p_items':[{'item_name':'تشكن فرايز','quantity':3,'unit_price':1600,'item_notes':'بدون شطة','addition_notes':'اتصال بالعميل'}]}
        page.wait_for_function("activeAdditionForm===null && lastToast.includes('تم حفظ الإضافة')")
        page.evaluate("""activeAdditionForm='a';drawOrders();const oldRpc=rpc;rpc=async(n,a)=>{const r=await oldRpc(n,a);return n==='ff52_regular_addition_create'?{...r,amount:r.amount+1}:r}""")
        regular.fill('1 تشكن')
        page.locator('[data-ff75-preview-addition]').click()
        page.wait_for_function("ff75AdditionReview?.items[0].quantity===1")
        save.click()
        page.wait_for_function("lastToast.includes('لم يؤكد الخادم')")
        assert page.evaluate("activeAdditionForm==='a' && ff75AdditionReview===null")
        assert regular.input_value()=='1 تشكن' and save.is_hidden()
        late=page.locator('#ff52LateItems')
        late.fill('1 جبن ذرة')
        late.locator('xpath=following-sibling::div[contains(@class,"ff-unified-wrapper")]//button').first.click()
        page.get_by_role('button',name='زيادة جبن شيدر وذرة',exact=True).click()
        page.locator('#ffUnifiedMenuReview').click()
        page.wait_for_function("window.ff75LateAdditionReview?.items[0].quantity===2")
        assert page.locator('#ff52LateSave').is_enabled() and page.locator('#ff52LateSave').is_visible()
        page.locator('#ff52LateSave').click()
        page.wait_for_function("calls.some(c=>c.name==='ff52_late_addition_create')")
        assert page.evaluate("calls.find(c=>c.name==='ff52_late_addition_create').args.p_items[0].quantity")==2
        page.wait_for_function("ff52LateOrderId===null && lastToast.includes('تم إرسال الإضافة')")
        # A contradictory server amount must not clear the draft or claim success.
        page.evaluate("""ff52LateOrderId='b';const previousRpc=rpc;rpc=async(name,args)=>{const r=await previousRpc(name,args);return name==='ff52_late_addition_create'?{...r,amount:r.amount+1}:r}""")
        late.fill('1 جبن ذرة')
        page.locator('#ff75LatePreview').click()
        page.wait_for_function("window.ff75LateAdditionReview?.items[0].quantity===1")
        page.locator('#ff52LateSave').click()
        page.wait_for_function("lastToast.includes('لم يؤكد الخادم')")
        assert page.evaluate("ff52LateOrderId==='b' && ff75LateAdditionReview===null")
        assert late.input_value()=='1 جبن ذرة' and page.locator('#ff52LateSave').is_hidden()
        # A confirmed reply consumes only the exact old review, even if its scope
        # changed while the RPC was in flight. A newer review must survive.
        page.evaluate("""window.heldAck=null;const beforeHeld=rpc;rpc=async(name,args)=>{
          if(['ff52_regular_addition_create','ff52_late_addition_create'].includes(name)){
            calls.push({name,args});const amount=args.p_items.reduce((n,x)=>n+x.quantity*x.unit_price,0);
            return new Promise(resolve=>window.heldAck=()=>{window.heldAck=null;resolve(name==='ff52_regular_addition_create'?{addition_id:'00000000-0000-4000-8000-000000000003',status:'pending',amount}:{addition_id:'00000000-0000-4000-8000-000000000004',state:'awaiting_driver',amount})});
          }return beforeHeld(name,args)}""")
        regular.fill('2 تشكن')
        page.locator('[data-ff75-preview-addition]').click()
        page.wait_for_function("ff75AdditionReview?.items[0].quantity===2")
        save.click()
        page.wait_for_function("typeof heldAck==='function'")
        page.evaluate("data.orders[0].branch_id='other';heldAck()")
        page.wait_for_function("lastToast.includes('تم حفظ الإضافة') && ff75AdditionReview===null")
        assert regular.input_value()=='2 تشكن' and save.is_hidden()
        page.evaluate("data.orders[0].branch_id='cairo'")
        regular.fill('2 تشكن')
        page.locator('[data-ff75-preview-addition]').click()
        page.wait_for_function("ff75AdditionReview?.items[0].quantity===2")
        save.click()
        page.wait_for_function("typeof heldAck==='function'")
        regular.fill('3 تشكن')
        page.locator('[data-ff75-preview-addition]').click()
        page.wait_for_function("ff75AdditionReview?.items[0].quantity===3")
        page.evaluate("window.newerReview=ff75AdditionReview;heldAck()")
        page.wait_for_function("lastToast.includes('تم حفظ الإضافة') && ff75AdditionReview===newerReview")
        assert regular.input_value()=='3 تشكن' and save.is_visible() and save.is_enabled()
        late.fill('2 جبن ذرة')
        page.locator('#ff75LatePreview').click()
        page.wait_for_function("ff75LateAdditionReview?.items[0].quantity===2")
        page.locator('#ff52LateSave').click()
        page.wait_for_function("typeof heldAck==='function'")
        page.evaluate("data.orders[1].branch_id='other';heldAck()")
        page.wait_for_function("lastToast.includes('تم إرسال الإضافة') && ff75LateAdditionReview===null")
        assert late.input_value()=='2 جبن ذرة' and page.locator('#ff52LateSave').is_hidden()
        page.evaluate("data.orders[1].branch_id='cairo'")
        page.evaluate("""data.role='driver';data.orders[0].cashier_stage='handed_over';
          additionData=[{id:'add',order_id:'a',status:'pending',amount:4800,items:[{quantity:3,item_name:'تشكن فرايز',line_total:4800,item_notes:'بدون شطة <script>'}],addition_notes:'اتصال بالعميل'}, {id:'late',order_id:'b',status:'invoiced',amount:600,late_state:'invoiced',items:[]}];
          drawDriver()""")
        assert page.locator('[data-progress="a"][data-phase="on_way"]').count()==0
        assert page.locator('[data-progress="b"][data-phase="delivered"]').count()==0
        assert 'بدون شطة <script>' in page.locator('#driverTasks').inner_text()
        assert page.locator('#driverTasks script').count()==0
        assert 'اتصال بالعميل' in page.locator('#driverTasks').inner_text()
        page.evaluate("additionData[0].status='invoiced';additionData[1].late_state='picked_up';drawDriver()")
        assert page.locator('[data-progress="a"][data-phase="on_way"]').is_visible()
        assert page.locator('[data-progress="b"][data-phase="delivered"]').is_visible()
        assert '6800 ريال' in page.locator('#driverTasks').inner_text()
        page.evaluate('additionReady=false;drawDriver()')
        assert page.locator('[data-progress="a"][data-phase="on_way"]').count()==0
        assert page.locator('[data-progress="b"][data-phase="delivered"]').count()==0
        ctx.close()
        print(f'PASS FIX-08 {width}px: actual parser/menu preview, draft sync, regular/late RPC payloads, original item notes on five role fixtures, notes escaping, invoice totals and delivery guards',flush=True)
    browser.close()
