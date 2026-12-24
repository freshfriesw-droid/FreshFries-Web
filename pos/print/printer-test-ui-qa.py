"""D3 printer test inside the cashier shell: the real index.html in a browser with a fake bridge.

Everything is served from this checkout; other requests are aborted and recorded. No account, network,
printer or stored data is used. Writes the printed pages and screenshots to printer-test-evidence/.
"""
import base64, os, pathlib
from playwright.sync_api import sync_playwright

root = pathlib.Path(__file__).resolve().parents[2]
origin = 'https://printer-qa.invalid'
out = root / 'printer-test-evidence'
out.mkdir(exist_ok=True)
passed = 0

def ck(name, ok):
    global passed
    assert ok, name
    passed += 1
    print('PASS', name)

BRIDGE = """(()=>{const ls=[];window.__qa={sent:[],mode:'two',hold:null};const reply=r=>setTimeout(()=>ls.forEach(l=>l({data:JSON.stringify(r)})),5);
window.FF360NativePrinter={postMessage(t){const m=JSON.parse(t);__qa.sent.push(m);
 const two=[{name:'RPP300-A',address:'00:11:22:AA:BB:01'},{name:'QA headset',address:'00:11:22:AA:BB:0F'}];
 const r=__qa.mode==='off'?{v:1,id:m.id,ok:false,error:'bluetooth_off'}:m.op==='list'?{v:1,id:m.id,ok:true,printers:__qa.mode==='none'?[]:two}:{v:1,id:m.id,ok:true,printed:atob(m.job).length};
 if(__qa.mode==='hold'){__qa.hold=()=>reply(r);return}reply(r)},addEventListener(t,l){if(t==='message')ls.push(l)}};})();"""
# A stand-in session: every server call fails and is counted, so a hidden write would be seen.
SESSION = """(role)=>{window.__rpc=[];rpc=async(n)=>{__rpc.push(n);throw Error('QA offline')};reload=async()=>{};user={id:'qa-'+role};data={role,branches:[],orders:[],drivers:[],users:[]};document.body.dataset.access='staff';document.getElementById('loginOverlay').classList.add('hidden')}"""
IDLE = "()=>!document.getElementById('ff360PrinterTestRefresh').disabled"
DECODE = """async(job)=>{const {decodeRasterJob}=await import('/pos/print/escpos-raster.mjs');const b=decodeRasterJob(Uint8Array.from(atob(job),c=>c.charCodeAt(0)));
 const c=new OffscreenCanvas(b.dots,b.height),x=c.getContext('2d'),i=x.createImageData(b.dots,b.height);for(let p=0;p<b.bits.length;p++){const v=b.bits[p]?0:255;i.data.set([v,v,v,255],p*4)}x.putImageData(i,0,0);
 const raw=new Uint8Array(await (await c.convertToBlob({type:'image/png'})).arrayBuffer());let s='';for(let k=0;k<raw.length;k+=8192)s+=String.fromCharCode(...raw.subarray(k,k+8192));
 let sides=true;for(let y=0;y<b.height;y++)if(!b.bits[y*b.dots]||!b.bits[y*b.dots+b.dots-1])sides=false;return {dots:b.dots,height:b.height,cut:b.cut,feed:b.feedLines,sides,png:btoa(s)}}"""

def serve(route):
    url = route.request.url
    path = url[len(origin):].split('?')[0] if url.startswith(origin + '/') else ''
    file = (root / (path.lstrip('/') or 'index.html')).resolve() if path else None
    if route.request.method != 'GET' or not file or root not in file.parents or not file.is_file():
        aborted.append((route.request.method, url))
        return route.abort()
    kind = {'.html': 'text/html', '.mjs': 'text/javascript', '.js': 'text/javascript', '.css': 'text/css', '.png': 'image/png'}.get(file.suffix, 'application/octet-stream')
    return route.fulfill(status=200, content_type=kind + ('; charset=utf-8' if kind.startswith('text') else ''), body=file.read_bytes())

aborted = []
with sync_playwright() as pw:
    path = os.environ.get('FF_QA_CHROME')
    browser = pw.chromium.launch(executable_path=path) if path else pw.chromium.launch(channel='chrome')
    plain = browser.new_page()
    plain.route('**/*', serve)
    loaded = []
    plain.on('request', lambda r: loaded.append(r.url))
    plain.goto(origin + '/')
    plain.evaluate(SESSION, 'manager')
    plain.wait_for_timeout(300)
    ck('outside the shell: sheets keep the browser print window', plain.evaluate("()=>typeof window.ff360ThermalPrint") == 'undefined')
    ck('outside the shell: no button, no dialog, module never loaded', plain.locator('#ff360PrinterTestOpen,#ff360PrinterTest').count() == 0 and not any('ff360-thermal-print' in u for u in loaded))
    plain.close()

    for width, height in ((390, 844), (800, 1280)):
        page = browser.new_page(viewport={'width': width, 'height': height}, timezone_id='Pacific/Kiritimati')
        errors, answers, asked = [], [], []
        page.on('pageerror', lambda e: errors.append(str(e)))
        def on_dialog(d):
            asked.append(d.message)
            d.accept() if answers and answers.pop(0) else d.dismiss()
        page.on('dialog', on_dialog)
        page.add_init_script(BRIDGE)
        page.route('**/*', serve)
        page.goto(origin + '/')
        button, box = page.locator('#ff360PrinterTestOpen'), page.locator('#ff360PrinterTest')
        device, status = page.locator('#ff360PrinterTestDevice'), page.locator('#ff360PrinterTest [role=status]')
        short, long = page.locator('[data-ff360-printer-test=short]'), page.locator('[data-ff360-printer-test=long]')
        ck(f'{width} hidden before sign-in', button.count() == 1 and button.is_hidden())
        for role in ('customer_service', 'supervisor', 'driver'):
            page.evaluate(SESSION, role)
            page.wait_for_timeout(50)
            ck(f'{width} not offered to {role}', button.is_hidden())
            page.evaluate("()=>resetUI()")
        for role in ('manager', 'cashier'):
            page.evaluate("()=>{__qa.sent=[];__qa.mode='two'}")
            page.evaluate(SESSION, role)
            button.wait_for(state='visible')
            page.evaluate("()=>document.querySelectorAll('.toast').forEach(n=>n.remove())")
            box_size = button.bounding_box()
            ck(f'{width} {role}: button is on screen and large enough to touch', box_size['x'] >= 0 and box_size['x'] + box_size['width'] <= width and box_size['height'] >= 38)
            button.click()
            page.wait_for_function("()=>__qa.sent.length===1")
            page.wait_for_function(IDLE)
            ck(f'{width} {role}: devices listed, none preselected, nothing sent', device.input_value() == '' and device.locator('option').count() == 3 and short.is_disabled() and long.is_disabled() and page.evaluate("()=>__qa.sent[0].op==='list'"))
            ck(f'{width} {role}: the screen says it is not an invoice', 'اختبار — ليس فاتورة' in box.inner_text() and 'لا يُسجل طلب أو فاتورة أو تحصيل' in box.inner_text())
            device.select_option('00:11:22:AA:BB:01')
            short.click()
            page.wait_for_timeout(100)
            ck(f'{width} {role}: refusing the confirmation sends nothing', len(asked) >= 1 and 'RPP300-A (00:11:22:AA:BB:01)' in asked[-1] and page.evaluate("()=>__qa.sent.length===1") and 'لم يُرسل شيء' in status.inner_text())
            for kind, b in (('short', short), ('long', long)):
                before = page.evaluate("()=>__qa.sent.length")
                answers.append(True)
                b.click()
                page.wait_for_function("n=>__qa.sent.length===n+1", arg=before)
                page.wait_for_function(IDLE)
                sent = page.evaluate("()=>__qa.sent.at(-1)")
                got = page.evaluate(DECODE, sent['job'])
                ck(f'{width} {role}: {kind} page is one 80 mm raster job to the chosen device, unbroken frame', sent['op'] == 'print' and sent['address'] == '00:11:22:AA:BB:01' and got['dots'] == 576 and got['sides'] and not got['cut'] and got['feed'] == 4 and (got['height'] < 1300 if kind == 'short' else 2500 < got['height'] < 4000))
                ck(f'{width} {role}: {kind} status asks to check the paper', 'تحقق من الورقة' in status.inner_text() and 'RPP300-A' in status.inner_text())
                (out / f'printed-{kind}.png').write_bytes(base64.b64decode(got['png']))
            page.screenshot(path=str(out / f'screen-{role}-{width}.png'))
            ck(f'{width} {role}: no overflow', page.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
            page.evaluate("()=>{__qa.mode='off'}")
            page.locator('#ff360PrinterTestRefresh').click()
            page.wait_for_function(IDLE)
            ck(f'{width} {role}: Bluetooth off is explained and the list is cleared', 'شغّل بلوتوث' in status.inner_text() and short.is_disabled())
            page.evaluate("()=>{__qa.mode='none'}")
            page.locator('#ff360PrinterTestRefresh').click()
            page.wait_for_function(IDLE)
            ck(f'{width} {role}: no paired device is explained', 'لا توجد أجهزة مقترنة' in status.inner_text())
            # Sign-out while the device list is pending: the late answer must not enable anything.
            page.evaluate("()=>{__qa.mode='hold'}")
            page.locator('#ff360PrinterTestRefresh').click()
            page.wait_for_function("()=>!!__qa.hold")
            page.evaluate("()=>{resetUI();__qa.hold();__qa.hold=null}")
            page.wait_for_function(IDLE)
            ck(f'{width} {role}: sign-out closes it and a late list is dropped', box.is_hidden() and button.is_hidden() and device.locator('option').count() == 0)
            sent = page.evaluate("()=>__qa.sent.length")
            page.evaluate("()=>{const d=document.getElementById('ff360PrinterTest');for(const b of d.querySelectorAll('[data-ff360-printer-test]')){b.disabled=false;b.click()}document.getElementById('ff360PrinterTestOpen').click()}")
            page.wait_for_timeout(100)
            ck(f'{width} {role}: old controls send nothing after sign-out', page.evaluate("()=>__qa.sent.length") == sent and box.is_hidden())
        # Cashier sheets take the same dialog and bridge instead of the browser's print window.
        page.evaluate("()=>{__qa.sent=[];__qa.mode='two';localStorage.removeItem('ff360-thermal-printer')}")
        page.evaluate(SESSION, 'cashier')
        preview = "w=>window.ff360PrintSalePreview({mode:'pos_preview_only',financial_posting:false,draft_persisted:false,payment_confirmed:false,can_issue_invoice:false,commercial_activation:false,business_day:'2026-12-24',lines:[{name:'سماش برجر دبل',quantity:2,unit_price:'1250.50',line_total:'2501.00',notes:'بدون بصل'},{name:'فرايز',quantity:1,unit_price:'900.00',line_total:'900.00',notes:null}],total:'3401.00',proposed:{cash:'3401.00',wallet:'0.00',bank:'0.00'},allocated:'3401.00',remaining:'0.00'},'فرع الاختبار',w)"
        sheet = page.locator('#ff360ThermalPrintSheet')
        for paper, dots, remembered in ((80, 576, ''), (58, 384, '00:11:22:AA:BB:01')):
            before = page.evaluate("()=>__qa.sent.length")
            ck(f'{width} sheet {paper}: goes to the thermal dialog, not the browser window', page.evaluate(preview, paper) == 'device' and page.locator('iframe[data-ff360-sale-preview-print]').count() == 0)
            page.wait_for_function("n=>__qa.sent.length===n+1", arg=before)
            page.wait_for_function(IDLE)
            ck(f'{width} sheet {paper}: only the sheet button, last confirmed printer or none', sheet.is_visible() and short.is_hidden() and long.is_hidden() and device.input_value() == remembered and str(paper) in box.inner_text())
            if remembered:
                ck(f'{width} sheet {paper}: a remembered printer still needs the button and the confirmation', page.evaluate("()=>__qa.sent.at(-1).op") == 'list' and sheet.is_enabled())
            else:
                ck(f'{width} sheet {paper}: no printer, no print', sheet.is_disabled())
                device.select_option('00:11:22:AA:BB:01')
            sheet.click()
            page.wait_for_timeout(100)
            ck(f'{width} sheet {paper}: refusing sends nothing', page.evaluate("()=>__qa.sent.at(-1).op") == 'list')
            answers.append(True)
            sheet.click()
            page.wait_for_function("()=>__qa.sent.at(-1).op==='print'")
            page.wait_for_function(IDLE)
            got = page.evaluate(DECODE, page.evaluate("()=>__qa.sent.at(-1).job"))
            ck(f'{width} sheet {paper}: one job at the chosen paper width', got['dots'] == dots and 300 < got['height'] < 1500 and page.evaluate("()=>__qa.sent.at(-1).address") == '00:11:22:AA:BB:01' and 'تحقق من خروج الورقة' in status.inner_text())
            (out / f'printed-sheet-{paper}.png').write_bytes(base64.b64decode(got['png']))
            page.locator('#ff360PrinterTestClose').click()
        before = page.evaluate("()=>__qa.sent.length")
        button.click()
        page.wait_for_function("n=>__qa.sent.length===n+1", arg=before)
        page.wait_for_function(IDLE)
        ck(f'{width} after a sheet the test page still preselects nothing', device.input_value() == '' and short.is_visible() and sheet.is_hidden())
        page.evaluate("()=>resetUI()")
        ck(f'{width} signed out: a sheet is refused', page.evaluate(preview, 80) is False and box.is_hidden())
        ck(f'{width} no page error', [e for e in errors if 'QA offline' not in e] == [])
        writes = page.evaluate("()=>__rpc")
        ck(f'{width} no order, sale, invoice or print record is written', not any(k in n for n in writes for k in ('invoice', 'sale', 'draft', 'create', 'collect', 'print')))
        page.close()
    ck('only page reads were attempted', all(m == 'GET' for m, _ in aborted))
    browser.close()
print(passed, 'checks passed')
