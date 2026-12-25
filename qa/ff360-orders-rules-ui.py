"""Approved order rules: fee from distance (256, 273), booking steps by role (261, 268), the pinned courier's fee (267), the cashier picker (282)."""
import ast, os
from pathlib import Path
from playwright.sync_api import sync_playwright

root = Path(__file__).resolve().parents[1]
origin = 'https://freshfriesz.com'
tree = ast.parse((root / 'scripts/a06-navigation-qa.py').read_text(encoding='utf-8'))
fixture = next(ast.literal_eval(n.value) for n in tree.body if isinstance(n, ast.Assign) and any(getattr(t, 'id', '') == 'fixture' for t in n.targets))
kinds = {'.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.png': 'image/png'}
passed = 0

def ck(name, ok, seen=None):
    global passed
    assert ok, (name, seen)
    passed += 1
    print('PASS', name)

def serve(route):
    url = route.request.url
    if route.request.method == 'GET' and url.startswith(origin + '/'):
        file = (root / (url[len(origin):].split('?')[0].lstrip('/') or 'index.html')).resolve()
        if root in file.parents and file.is_file():
            return route.fulfill(status=200, content_type=kinds.get(file.suffix, 'application/octet-stream'), body=file.read_bytes())
    return route.abort()

with sync_playwright() as pw:
    path = os.environ.get('FF_QA_CHROME')
    browser = pw.chromium.launch(executable_path=path) if path else pw.chromium.launch(channel='chrome')

    def enter(role, width=390):
        page = browser.new_page(viewport={'width': width, 'height': 844}, service_workers='block', reduced_motion='reduce')
        page.set_default_timeout(8000)
        page.errors = []
        page.on('pageerror', lambda e: page.errors.append(str(e)))
        page.route('**/*', serve)
        page.goto(origin + '/')
        page.evaluate(fixture, role)
        page.evaluate("window.dispatchEvent(new Event('ff-assembly-snapshot-success'))")
        page.wait_for_timeout(500)
        return page

    page = enter('customer_service')
    fee = lambda km: page.evaluate('k=>ffFeeFromDistance(k)?.fee??null', km)
    cases = {'0.5': 300, '1.8': 300, '1.88': 300, '2': 300, '2.49': 300, '2.5': 400, '3.12': 400, '3.13': 500, '4.1': 500, '4.12': 500, '4.13': 700, '4.99': 700, '5': 800, '6.24': 800, '6.25': 1000, '7.5': 1000, '8.12': 1200, '8.13': 1300, '10': 1600, '٤٫٢': 700}
    seen = {k: fee(k) for k in cases}
    ck('approved bands', seen == cases, {k: (seen[k], cases[k]) for k in cases if seen[k] != cases[k]})
    ck('no fee is guessed from a bad distance', [fee(x) for x in ('', '0', '-1', 'x', '1e1', '100', '4.123')] == [None] * 7)
    ck('beyond 7.5 km needs the branch', page.evaluate("[ffFeeFromDistance('7.5').approval,ffFeeFromDistance('7.51').approval]") == [False, True])
    left = lambda iso, close, closed=False: page.evaluate("([t,c,x])=>ffDeliveryMinutesLeft([0,1,2,3,4,5,6].map(d=>({day_of_week:d,opens_at:'09:00:00',closes_at:c,closed:x})),Date.parse(t))", [iso, close, closed])
    ck('last delivery order is half an hour before closing, past midnight too', [left('2026-12-25T21:29:00Z', '01:00:00'), left('2026-12-25T21:30:00Z', '01:00:00'), left('2026-12-25T18:29:00Z', '22:00:00'), left('2026-12-25T10:00:00Z', None, True)] == [1, 0, 1, 0])
    ck('hours not recorded say nothing', page.evaluate("ffDeliveryMinutesLeft([])===null&&ffDeliveryMinutesLeft(null)===null"))
    page.evaluate("()=>{data.branches[0].code='cairo';newBranch.innerHTML='<option value=\"'+data.branches[0].id+'\">القاهرة</option>';document.querySelector('#ffx-nav [data-key=\"new\"]').click();document.querySelector('[data-ff-order-step=\"3\"]').click();const old=rpc;rpc=async(n,a)=>n==='ff_a05_branch_policy'?{hours:[0,1,2,3,4,5,6].map(d=>({day_of_week:d,closes_at:null,closed:true}))}:old(n,a);window.__now=Date.now;Date.now=()=>Date.parse('2026-12-25T07:00:00Z')}")
    km = page.locator('#ffFeeKm')
    km.fill('8.13')
    ck('distance shows its fee and the approval it needs', '1300' in page.locator('#ffFeeSaid').inner_text() and 'موافقة الفرع' in page.locator('#ffFeeSaid').inner_text() and page.locator('#newFee').input_value() == '')
    page.get_by_role('button', name='استعمال هذه الأجرة').click()
    ck('the fee is written only when asked', page.locator('#newFee').input_value() == '1300')
    page.locator('#newBranch').dispatch_event('change')
    page.locator('#ffOrderRules').filter(has_text='انتهى وقت').wait_for()
    free = page.locator('#ffFeeCalc button', has_text='توصيل مجاني')
    ck('Cairo universities are free at ten in the morning', free.count() == 3, free.all_inner_texts())
    free.first.click()
    ck('a free delivery is an explicit zero', page.locator('#newFee').input_value() == '0' and km.input_value() == '')
    page.evaluate("()=>{data.branches[0].code='khamseen'}")
    page.locator('#newBranch').dispatch_event('change')
    page.wait_for_function("document.querySelectorAll('#ffFeeCalc .actions button').length===1")
    ck('Khamseen has the Lebanese University', 'اللبنانية' in free.inner_text())
    page.evaluate("()=>{Date.now=()=>Date.parse('2026-12-25T13:00:00Z')}")
    page.locator('#newBranch').dispatch_event('change')
    page.wait_for_function("document.querySelectorAll('#ffFeeCalc .actions button').length===0")
    ck('nothing is free from four in the afternoon', free.count() == 0)
    ck('no sideways scroll', page.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
    ck('no page error', not page.errors, page.errors)
    page.close()

    page = enter('customer_service')
    stage = lambda s, role, direct=True: page.evaluate("([s,r,d])=>{const e=document.createElement('div');e.innerHTML=ff49ReserveStages(s,r,d);return [...e.querySelectorAll('button')].map(b=>b.dataset.ff49ReserveNext||(b.dataset.ff49ReserveEdit?'edit':'cancel'))}", [s, role, direct])
    ck('the cashier starts a new booking at once', stage('new', 'cashier') == ['preparing'] and stage('confirmed', 'cashier') == ['preparing'])
    ck('the cashier never edits or cancels', all(not {'edit', 'cancel'} & set(stage(s, 'cashier')) for s in ('new', 'reviewed', 'confirmed', 'preparing', 'ready', 'collected', 'cancelled')))
    ck('customer service edits and cancels only', stage('new', 'customer_service') == ['edit', 'cancel'] and stage('preparing', 'customer_service') == ['edit', 'cancel'])
    ck('a finished booking has no button', stage('collected', 'manager') == [] and stage('cancelled', 'manager') == [])
    ck('an older server keeps the older steps', stage('new', 'cashier', False) == [] and stage('new', 'customer_service', False) == ['reviewed', 'cancel'])
    page.evaluate("""()=>{window.calls=[];const row={id:'r1',revision:3,branch_id:data.branches[0].id,customer_name:'QA <b>',customer_phone:'700000000',pickup_at:'2026-12-26T09:00:00+00:00',pickup_unspecified:false,status:'new',items:[],notes:'QA',direct:true};
      rpc=async(n,a)=>{calls.push([n,a]);if(n==='ff49_reservations_list')return [row];if(n==='ff49_reservation_edit'){if(window.stale)throw Error('تغير الحجز');return {reservation_id:'r1',revision:4}}return []};ff49OpenReservations()}""")
    card = page.locator('[data-ff49-reserve-id="r1"]')
    card.locator('[data-ff49-reserve-edit]').click()
    ck('edit starts from the saved values in Yemen time', card.locator('[data-ff49-edit="pickup"]').input_value() == '2026-12-26T12:00' and card.locator('[data-ff49-edit="name"]').input_value() == 'QA <b>')
    page.evaluate('ff49RefreshReservations(true)')
    page.wait_for_timeout(200)
    ck('a quiet refresh keeps the form', card.locator('[data-ff49-reserve-form]').count() == 1)
    page.evaluate('stale=true')
    card.locator('[data-ff49-edit="phone"]').fill('711111111')
    card.get_by_role('button', name='حفظ التعديل').click()
    page.wait_for_timeout(200)
    ck('a refused edit keeps what was typed', card.locator('[data-ff49-edit="phone"]').input_value() == '711111111')
    page.evaluate('stale=false')
    card.get_by_role('button', name='حفظ التعديل').click()
    card.locator('[data-ff49-reserve-form]').wait_for(state='detached')
    sent = page.evaluate("calls.filter(x=>x[0]==='ff49_reservation_edit').at(-1)[1]")
    ck('edit sends the known revision and no items', sent == {'p_id': 'r1', 'p_revision': 3, 'p_customer_name': 'QA <b>', 'p_phone': '711111111', 'p_pickup': '2026-12-26T09:00:00+00:00', 'p_notes': 'QA'}, sent)
    ck('booking: no page error', not page.errors, page.errors)
    page.close()

    # The pinned courier: the normal fee travels with the order only when the server asks for it.
    for asks in (True, False):
        page = enter('manager')
        page.evaluate("""asks=>{window.calls=[];const b=data.branches[0];newBranch.innerHTML='<option value="'+b.id+'">القاهرة</option>';ff49LoadCatalog=async()=>true;ff49ParseItemsAndNotes=()=>({items:[{name:'QA',qty:1,price:1000}],notes:'',meta:{},errors:[],warnings:[]});reload=async()=>{};
          rpc=async(n,a)=>{calls.push([n,a]);if(n==='ff62_get_pinned')return {branch_id:b.id,driver_id:'d1',driver_name:'QA',...(asks?{fee_required:true}:{})};if(n==='ff62_cairo_drivers')return [];if(n==='ff_special_courier_status')return {active:0,capacity:5};if(n==='ff_confirm_pinned_order')return {order_number:1};return []};
          newPhone.value='700000000';newArea.value='QA';newItems.value='1 QA';newBranch.dispatchEvent(new Event('change'))}""", asks)
        page.wait_for_function("!document.getElementById('ffpcDirect').disabled")
        page.evaluate('ffpcDirect.click()')
        page.wait_for_timeout(200)
        if asks:
            ck('pinned: a missing fee stops the order', page.locator('#ffPinnedPreview').is_hidden())
            page.evaluate("newFee.value='500';ffpcDirect.click()")
            page.wait_for_timeout(200)
        text = page.locator('#ffpcSummary').inner_text()
        ck(f'pinned preview shows the fee and total ({asks})', ('500 ريال' in text and '1500' in text) if asks else '0 ريال' in text, text)
        page.locator('#ffpcConfirm').click()
        page.wait_for_function("calls.some(x=>x[0]==='ff_confirm_pinned_order')")
        args = page.evaluate("calls.find(x=>x[0]==='ff_confirm_pinned_order')[1]")
        ck(f'pinned sends the fee only to a server that takes it ({asks})', args.get('p_delivery_fee') == (500 if asks else None) and ('p_delivery_fee' in args) == asks, args)
        page.close()
    browser.close()
print('ORDER RULES PASS', passed)
