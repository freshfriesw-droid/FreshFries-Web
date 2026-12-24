"""F7/D3 sale without a network, in the real index.html: synthetic server, account and menu only.

Everything is served from this checkout; other requests are aborted. Run with FF_QA_CHROME or system Chrome.
"""
import os, pathlib
from playwright.sync_api import sync_playwright

root = pathlib.Path(__file__).resolve().parents[1]
origin = 'https://offline-qa.invalid'
out = root / 'offline-sale-evidence'
out.mkdir(exist_ok=True)
FLAG = "window.FF_CONFIG={"
passed = 0
# FF_QA_WIDTH runs one width, so that both can run side by side.
SIZES = [x for x in ((390, 844), (1280, 900)) if os.environ.get('FF_QA_WIDTH') in (None, str(x[0]))]
assert SIZES

def ck(name, ok):
    global passed
    assert ok, name
    passed += 1
    print('PASS', name)

def serve(enabled):
    def handler(route):
        url = route.request.url
        path = url[len(origin):].split('?')[0] if url.startswith(origin + '/') else ''
        file = (root / (path.lstrip('/') or 'index.html')).resolve() if path else None
        if route.request.method != 'GET' or not file or root not in file.parents or not file.is_file():
            return route.abort()
        body = file.read_bytes()
        if file.name == 'index.html' and enabled:
            text = body.decode('utf-8')
            assert text.count(FLAG) == 1
            body = text.replace(FLAG, FLAG + 'offline_sale:true,').encode('utf-8')
        kind = {'.html': 'text/html', '.mjs': 'text/javascript', '.js': 'text/javascript', '.css': 'text/css', '.png': 'image/png'}.get(file.suffix, 'application/octet-stream')
        return route.fulfill(status=200, content_type=kind + ('; charset=utf-8' if kind.startswith('text') else ''), body=body)
    return handler

SIGN_IN = """async()=>{const m=await import('/qa/ff360-offline-sale-server.mjs');window.__m=m;const s=window.__s=m.createServer(),{rows}=m.catalog();
 // What the server holds survives a page reload in reality, so it does here too.
 const old=JSON.parse(sessionStorage.getItem('qa-server')||'null');if(old){s.n=old.n;for(const k of ['drafts','invoices','collections'])s[k]=new Map(old[k])}
 window.__keep=()=>sessionStorage.setItem('qa-server',JSON.stringify({n:s.n,drafts:[...s.drafts],invoices:[...s.invoices],collections:[...s.collections]}));
 window.__signIn=(employee,session)=>{const b64=o=>btoa(JSON.stringify(o)).replace(/=+$/,'').replace(/\\+/g,'-').replace(/\\//g,'_'),token='x.'+b64({sub:employee,session_id:session})+'.x';
  const quiet={on:()=>quiet,subscribe:()=>quiet,unsubscribe(){}};client={channel:()=>quiet,removeChannel:async()=>{},auth:{getSession:async()=>({data:{session:{access_token:token,user:{id:employee}}},error:null})}};user={id:employee};
  data={role:'cashier',branches:[{id:m.IDS.branch,code:'cairo'}],cashier_desk:{code:m.IDS.desk,label:'QA',branch_id:m.IDS.branch},orders:[],drivers:[],users:[]};document.body.dataset.access='staff'};
 window.__down=false;rpc=async n=>{if(__down)throw new TypeError('Failed to fetch');if(n!=='ff49_catalog')throw Error('unexpected '+n);return rows};reload=async()=>{};
 window.fetch=async(url,o)=>{url=String(url);if(__down)throw new TypeError('Failed to fetch');const json=(v,status=200)=>new Response(JSON.stringify(v),{status});
  if(url.endsWith('/rpc/ff_public_menu_live'))return json(m.catalog().catalog);
  if(url.endsWith('/functions/v1/ff360-master-editor')){if(!/^Bearer x\\./.test(o.headers.Authorization))return json({},401);try{return json({ok:true,result:await s.post(JSON.parse(o.body))})}catch(e){if(e.status)return json({ok:false},e.status);throw e}finally{__keep()}}
  throw new TypeError('Failed to fetch')};
 document.getElementById('loginOverlay').classList.add('hidden');for(const id of ['staffView','driverView'])document.getElementById(id)?.classList.add('hidden');const v=document.getElementById('cashierView');v.classList.remove('hidden');v.hidden=false;
 __signIn(m.IDS.employee,m.IDS.session);window.dispatchEvent(new Event('ff-assembly-snapshot-success'))}"""

PIN = '482915'
def new_pin(page, pin=PIN):
    page.locator('#ff360OfflinePin').fill(pin); page.locator('#ff360OfflinePin2').fill(pin); page.locator('#ff360OfflinePinSave').click()
def unlock(page, pin=PIN):
    page.locator('#ff360OfflinePin').fill(pin); page.locator('#ff360OfflineUnlock').click()

with sync_playwright() as pw:
    path = os.environ.get('FF_QA_CHROME')
    browser = pw.chromium.launch(executable_path=path) if path else pw.chromium.launch(channel='chrome')

    off = browser.new_page(service_workers='block')
    loaded = []
    off.on('request', lambda r: loaded.append(r.url))
    off.route('**/*', serve(False))
    off.goto(origin + '/')
    off.evaluate(SIGN_IN)
    off.wait_for_timeout(500)
    ck('off by default: no panel, no module, no stored data', off.locator('#ff360OfflineSale').count() == 0 and not any('scripts/ff360-offline' in u for u in loaded) and 'ff360-offline-queue' not in off.evaluate("async()=>(await indexedDB.databases()).map(d=>d.name)"))
    off.close()

    for width, height in SIZES:
        ctx = browser.new_context(viewport={'width': width, 'height': height}, service_workers='block', reduced_motion='reduce', timezone_id='Pacific/Kiritimati')
        ctx.route('**/*', serve(True))
        page = ctx.new_page()
        page.set_default_timeout(10000)
        errors, asked, answer = [], [], [True]
        page.on('pageerror', lambda e: errors.append(str(e)))
        page.on('dialog', lambda d: (asked.append(d.message), d.accept() if answer[0] else d.dismiss()))
        page.goto(origin + '/')
        page.evaluate(SIGN_IN)
        panel, status, counts = page.locator('#ff360OfflineSale'), page.locator('#ff360OfflineStatus'), page.locator('#ff360OfflineCounts')
        says = lambda t: (page.wait_for_function("t=>document.getElementById('ff360OfflineStatus').textContent.includes(t)", arg=t), page.wait_for_function("()=>!document.getElementById('ff360OfflinePrepare').disabled"))
        server = lambda k: page.evaluate("k=>__s[k].size", k)
        add = lambda i: page.locator(f'[data-ff360-offline-item="{i}"]').first.click()
        page.wait_for_selector('#ff360OfflinePinSave')
        ck(f'{width} without a PIN nothing is prepared or registered', page.locator('[data-ff360-offline-item]').count() == 0 and page.locator('#ff360OfflinePrepare').is_disabled() and page.evaluate("()=>__s.calls.length===0&&localStorage.getItem('ff360-offline-ready')===null"))
        pinsaid = lambda t: page.wait_for_function("t=>document.getElementById('ff360OfflinePinStatus').textContent.includes(t)", arg=t)
        new_pin(page, '123456'); pinsaid('غير متسلسلة')
        page.evaluate("()=>{__down=true}"); new_pin(page); pinsaid('يحتاج اتصالًا')
        ck(f'{width} a PIN cannot be set without the server', page.evaluate("()=>localStorage.getItem('ff360-offline-pin')===null"))
        page.evaluate("()=>{__down=false}"); new_pin(page)
        says('جاهز للعمل دون إنترنت: 28')
        ck(f'{width} the PIN is never sent and the device is registered once prepared', page.evaluate("p=>!JSON.stringify(__s.calls).includes(p)&&!localStorage.getItem('ff360-offline-pin').includes(p)&&[...__s.devices.values()].map(x=>x.state).join()==='register'", PIN))
        ck(f'{width} prepared by itself at sign-in and nothing saved on the server', panel.is_visible() and server('drafts') == 0)
        ck(f'{width} save is locked with an empty cart', page.locator('#ff360OfflineSave').is_disabled())

        page.evaluate("()=>{__down=true}")
        add('m1'); add('m1'); add('b1')
        ck(f'{width} total before saving', 'الإجمالي: 2601' in page.locator('#ff360OfflineCart').inner_text())
        answer[0] = False
        page.locator('#ff360OfflineSave').click(); says('لم يُحفظ شيء')
        ck(f'{width} declining keeps the cart and saves nothing', '2601' in asked[-1] and page.locator('[data-ff360-offline-record]').count() == 0 and page.locator('#ff360OfflineCart strong').count() == 1)
        answer[0] = True
        page.locator('#ff360OfflineSave').click(); says('لا اتصال بالخادم الآن')
        ck(f'{width} saved on the device while down', 'بانتظار الإرسال: 1' in counts.inner_text() and 'لا تُقفل الوردية' in counts.inner_text() and server('invoices') == 0)
        add('m2')
        page.locator('#ff360OfflineMethod').select_option('wallet')
        page.locator('#ff360OfflineSave').click(); says('أدخل مرجع التحويل')
        ck(f'{width} a wallet payment needs its reference', page.locator('[data-ff360-offline-record]').count() == 1)
        page.locator('#ff360OfflineRef').fill('QA-REF-9')
        page.locator('#ff360OfflineSave').click(); says('المبيعات محفوظة')
        ck(f'{width} the form returns to cash', page.locator('#ff360OfflineMethod').input_value() == 'cash' and page.locator('#ff360OfflineRef').is_hidden())
        panel.screenshot(path=str(out / f'offline-{width}.png'))
        ck(f'{width} no sideways overflow', page.evaluate("()=>{const p=document.getElementById('ff360OfflineSale');return p.scrollWidth<=p.clientWidth+1}"))

        page.locator('[data-ff360-offline-record] [data-ff360-sheet-print]').first.click()
        text = page.frame_locator('iframe[data-ff360-sale-preview-print]').locator('body').inner_text(timeout=5000)
        ck(f'{width} provisional slip', 'ليس فاتورة رسمية' in text and 'POS-' in text and 'الإجمالي' in text)

        # A void is possible only for a sale that was never tried.
        page.evaluate("()=>Object.defineProperty(navigator,'onLine',{configurable:true,get:()=>false})")
        add('m3'); page.locator('#ff360OfflineSave').click(); says('حُفظ البيع بالرقم المؤقت')
        record = lambda n: page.locator('[data-ff360-offline-record]').filter(has_text='-%06d' % n)
        cancel = lambda n: record(n).get_by_role('button', name='إلغاء قبل الإرسال').count()
        # The first was sent without an answer; sending stopped there, so the later ones were never tried.
        ck(f'{width} a sale that may have reached the server cannot be cancelled', [cancel(1), cancel(2), cancel(3)] == [0, 1, 1])
        void = record(3)
        void.get_by_role('button', name='إلغاء قبل الإرسال').click(); says('اكتب سبب الإلغاء')
        void.locator('input').fill('طلب العميل الإلغاء'); void.get_by_role('button', name='إلغاء قبل الإرسال').click(); says('أعد المبلغ للعميل')
        ck(f'{width} cancelled on the device', page.locator('[data-ff360-offline-record="void_local"]').count() == 1)

        # Another cashier on the same device: nothing of the first one's sales is shown or sent.
        page.evaluate("()=>{__down=false;delete navigator.onLine;__signIn('00000000-0000-4000-8000-000000000009','00000000-0000-4000-8000-000000000010');window.dispatchEvent(new Event('ff-assembly-snapshot-success'))}")
        ck(f'{width} another cashier needs an own PIN', page.locator('#ff360OfflineUnlock').is_hidden() and page.locator('[data-ff360-offline-item]').count() == 0)
        new_pin(page, '739164'); says('جاهز للعمل'); page.wait_for_function("()=>document.getElementById('ff360OfflineCounts').textContent.includes('لوردية أو كاشير آخر: 2')")
        page.locator('#ff360OfflineSync').click(); says('لا مبيعات')
        ck(f'{width} another cashier sees and sends nothing', page.locator('[data-ff360-offline-record]').count() == 0 and server('invoices') == 0)

        # The page is restarted, then the first cashier returns with a new session; one reply is lost.
        page.reload(); page.evaluate(SIGN_IN)
        page.evaluate("()=>{let n=0;__s.mode=b=>b.command==='invoice_issue'&&!n++?'lost':'ok'}")
        page.wait_for_function("()=>document.getElementById('ff360OfflineCounts').textContent.includes('الإرسال')&&!document.getElementById('ff360OfflineSync').disabled")
        ck(f'{width} after a restart the screen is locked, the unsent count stays in sight', page.locator('[data-ff360-offline-item]').count() == 0 and page.locator('#ff360OfflineList').is_hidden() and page.locator('#ff360OfflineEnd').is_disabled() and counts.is_visible())
        unlock(page, '739164'); pinsaid('غير صحيح'); ck(f"{width} the other cashier's PIN does not open it", page.locator('[data-ff360-offline-item]').count() == 0)
        unlock(page); page.wait_for_selector('[data-ff360-offline-item]')
        for _ in range(4):
            page.wait_for_timeout(2600)
            if 'مؤكد: 2' in counts.inner_text(): break
            page.locator('#ff360OfflineSync').click(); page.wait_for_function("()=>!document.getElementById('ff360OfflinePrepare').disabled")
        ck(f'{width} after a restart and a lost reply each sale is confirmed once', 'مؤكد: 2' in counts.inner_text() and server('invoices') == 2 and server('collections') == 2)
        totals = page.evaluate("()=>[...__s.collections.values()].map(c=>[c.amount,c.method,c.ref]).sort((a,b)=>b[0]-a[0])")
        ck(f'{width} paid in full with the right method', totals == [[2601, 'cash', None], [600, 'wallet', 'QA-REF-9']])

        # Finishing: refused while a sale is unsent; then the device tells the server and saves nothing more for this shift.
        page.evaluate("()=>{__down=true}"); add('m5'); page.locator('#ff360OfflineSave').click(); says('محفوظ')
        page.locator('#ff360OfflineEnd').click(); says('ما زالت مبيعات غير مرسلة')
        ck(f'{width} the shift cannot be closed while a sale is unsent', page.evaluate("()=>__s.close()===false&&__s.shift"))
        page.evaluate("()=>{__down=false}"); page.wait_for_timeout(2600); page.locator('#ff360OfflineSync').click(); page.wait_for_function("()=>document.getElementById('ff360OfflineCounts').textContent.includes('مؤكد: 3')"); page.wait_for_function("()=>!document.getElementById('ff360OfflineEnd').disabled")
        page.evaluate("()=>{__s.mode=b=>b.action==='offline_shift'?'down':'ok'}"); add('m6'); page.locator('#ff360OfflineEnd').click(); says('لم يصل الخبر')
        ck(f'{width} a finish the server did not hear stops selling and still blocks the closing', page.locator('[data-ff360-offline-item]').count() == 0 and page.locator('#ff360OfflineSave').is_disabled() and page.evaluate("()=>__s.close()===false&&localStorage.getItem('ff360-offline-ready')===null"))
        page.evaluate("()=>{__s.mode=()=>'ok'}"); page.locator('#ff360OfflineEnd').click(); says('يمكن للمدير إقفال')
        ck(f'{width} finished: the device is released with nothing to review', page.locator('#ff360OfflineEnd').is_disabled() and page.evaluate("()=>__s.devices.size===1&&[...__s.devices.values()][0].review===0"))
        page.evaluate("()=>window.dispatchEvent(new Event('online'))"); page.wait_for_timeout(300)
        ck(f'{width} it does not register again by itself', page.locator('[data-ff360-offline-item]').count() == 0 and page.evaluate("()=>[...__s.devices.values()][0].state==='release'"))
        page.locator('#ff360OfflinePrepare').click(); says('جاهز للعمل'); ck(f'{width} only the cashier returns to it', page.evaluate("()=>[...__s.devices.values()][0].state==='register'") and page.locator('[data-ff360-offline-item]').count() >= 28)
        page.evaluate("()=>{__s.offline=false}"); page.locator('#ff360OfflinePrepare').click(); says('غير مفتوح لهذا الفرع'); ck(f'{width} a branch that is not open for it sells nothing offline', page.locator('[data-ff360-offline-item]').count() == 0)
        page.evaluate("()=>{__s.offline=true}"); page.locator('#ff360OfflinePrepare').click(); says('جاهز للعمل')

        page.evaluate("()=>{__s.shift=false}"); add('m4')
        page.locator('#ff360OfflineSave').click(); page.wait_for_selector('[data-ff360-offline-record="conflict"]')
        ck(f'{width} a refused sale waits for the manager', 'يحتاج مراجعة المدير: 1' in counts.inner_text() and server('invoices') == 3)
        page.wait_for_function("()=>!document.getElementById('ff360OfflinePrepare').disabled")
        page.locator('#ff360OfflinePrepare').click(); says('لا توجد وردية مفتوحة')
        ck(f'{width} no sale without a shift', page.locator('[data-ff360-offline-item]').count() == 0 and page.locator('#ff360OfflineSave').is_disabled())
        page.evaluate("()=>{user=null;data={};window.dispatchEvent(new Event('ff-luxe-session-reset'))}")
        ck(f'{width} signed out: hidden and empty', panel.is_hidden() and page.locator('[data-ff360-offline-record]').count() == 0)
        ck(f'{width} no page errors {errors[:2]}', errors == [])
        ctx.close()
    browser.close()
print('checks', passed)
