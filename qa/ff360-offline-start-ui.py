"""F7/D3 opening the app again with no network at all: real service worker, real cache, a real server that is stopped.

The server answers like the host (/x.html is redirected to /x). Synthetic account, menu and sales only.
"""
import ast, http.server, os, pathlib, threading
from playwright.sync_api import sync_playwright

root = pathlib.Path(__file__).resolve().parents[1]
FLAG = 'window.FF_CONFIG={'
tree = ast.parse((root / 'qa/ff360-offline-sale-ui.py').read_text(encoding='utf-8'))
SIGN_IN = next(ast.literal_eval(n.value) for n in tree.body if isinstance(n, ast.Assign) and getattr(n.targets[0], 'id', '') == 'SIGN_IN')
TYPES = {'.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.png': 'image/png', '.webmanifest': 'application/manifest+json'}
passed = 0

def ck(name, ok):
    global passed
    assert ok, name
    passed += 1
    print('PASS', name)

class Host(http.server.BaseHTTPRequestHandler):
    enabled = True
    def log_message(self, *a): pass
    def do_GET(self):
        path = self.path.split('?')[0]
        if path.endswith('.html'):
            self.send_response(307); self.send_header('Location', '/' if path == '/index.html' else path[:-5]); self.end_headers(); return
        file = (root / (path.lstrip('/') or 'index.html')).resolve()
        if not file.is_file(): file = file.with_name(file.name + '.html')
        if root not in file.parents or not file.is_file():
            self.send_response(404); self.end_headers(); return
        body = file.read_bytes()
        if file.name == 'index.html' and self.enabled:
            text = body.decode('utf-8'); assert text.count(FLAG) == 1
            body = text.replace(FLAG, FLAG + 'offline_sale:true,').encode('utf-8')
        self.send_response(200); self.send_header('Content-Type', TYPES.get(file.suffix, 'application/octet-stream')); self.send_header('Content-Length', str(len(body))); self.end_headers()
        try: self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError): pass

class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

def up(port=0):
    s = Server(('127.0.0.1', port), Host); threading.Thread(target=s.serve_forever, daemon=True).start(); return s
def down(s): s.shutdown(); s.server_close()

PIN = '482915'
def new_pin(page, pin=PIN):
    page.locator('#ff360OfflinePin').fill(pin); page.locator('#ff360OfflinePin2').fill(pin); page.locator('#ff360OfflinePinSave').click()
def unlock(page, pin=PIN):
    page.locator('#ff360OfflinePin').fill(pin); page.locator('#ff360OfflineUnlock').click()

with sync_playwright() as pw:
    path = os.environ.get('FF_QA_CHROME')
    # Nothing outside this machine is reachable, so the page never meets a real service.
    args = ['--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1']
    browser = pw.chromium.launch(executable_path=path, args=args) if path else pw.chromium.launch(channel='chrome', args=args)
    kept = "()=>localStorage.getItem('ff360-offline-ready')"
    try:
        for width, height in ((390, 844), (1280, 900)):
            # A device nobody prepared: the plain page, and it does appear although the host redirects it.
            Host.enabled = False
            srv = up(); port = srv.server_address[1]; home = f'http://127.0.0.1:{port}/'
            ctx = browser.new_context(viewport={'width': width, 'height': height}); page = ctx.new_page(); page.set_default_timeout(15000)
            page.goto(home, wait_until='domcontentloaded'); page.evaluate("async()=>{await navigator.serviceWorker.ready}"); page.wait_for_function("async()=>!!(await caches.match('./offline.html'))")
            down(srv); page.goto(home)
            page.wait_for_timeout(300)
            ck(f'{width} plain offline page appears and offers no sale', 'لا يوجد اتصال' in page.inner_text('main') and page.locator('#ff360OfflineStart').count() == 0 and page.evaluate("async()=>!(await caches.keys()).includes('ff360-offline-sale-v1')"))
            ctx.close()

            Host.enabled = True
            srv = up(port)
            ctx = browser.new_context(viewport={'width': width, 'height': height}, reduced_motion='reduce'); page = ctx.new_page(); page.set_default_timeout(15000)
            errors, asked = [], []
            page.on('pageerror', lambda e: errors.append(str(e)))
            page.on('dialog', lambda d: (asked.append(d.message), d.accept()))
            page.goto(home, wait_until='domcontentloaded'); page.evaluate("async()=>{await navigator.serviceWorker.ready}"); page.evaluate(SIGN_IN); new_pin(page)
            page.wait_for_function(kept)
            saved = page.evaluate(kept)
            ck(f'{width} the prepared record holds no token, customer or amount', page.evaluate("t=>{const r=JSON.parse(t);return Object.keys(r).sort().join()==='branch,branch_id,desk,employee,prepared,session,shift_id,v'&&Object.keys(r.prepared).sort().join()==='at,business_day,catalog_hash,items'}", saved) and 'x.' not in saved)

            down(srv); page.goto(home)
            panel, status = page.locator('#ff360OfflineSale'), page.locator('#ff360OfflineStatus')
            says = lambda t: page.wait_for_function("t=>document.getElementById('ff360OfflineStatus')?.textContent.includes(t)", arg=t)
            says('يعمل دون إنترنت')
            ck(f'{width} without a network the sale screen asks for the PIN and offers no new one', page.locator('[data-ff360-offline-item]').count() == 0 and page.locator('#ff360OfflineUnlock').is_visible() and page.locator('#ff360OfflinePinNew').is_hidden() and page.locator('#ff360OfflinePinSave').is_hidden())
            unlock(page, '000001'); page.wait_for_function("()=>document.getElementById('ff360OfflinePinStatus').textContent.includes('غير صحيح')"); ck(f'{width} a wrong PIN opens nothing', page.locator('[data-ff360-offline-item]').count() == 0)
            unlock(page); page.wait_for_selector('[data-ff360-offline-item]')
            ck(f'{width} the sale opens again with the server gone', panel.is_visible() and page.locator('[data-ff360-offline-item]').count() >= 28 and page.locator('#ff360OfflineSync').is_hidden())
            page.locator('[data-ff360-offline-item="m1"]').first.click(); page.locator('[data-ff360-offline-item="m1"]').first.click()
            page.locator('#ff360OfflineSave').click(); says('حُفظ البيع بالرقم المؤقت')
            page.wait_for_selector('[data-ff360-offline-record]'); amount = page.evaluate("async()=>new Promise(d=>{const o=indexedDB.open('ff360-offline-queue');o.onsuccess=()=>{const db=o.result,n=db.objectStoreNames[0],q=db.transaction(n).objectStore(n).getAll();q.onsuccess=()=>{db.close();d(q.result.map(x=>x.payload?.total).filter(Boolean)[0])}}})")
            ck(f'{width} the sale is saved on the device', 'بانتظار الإرسال: 1' in page.locator('#ff360OfflineCounts').inner_text() and int(amount) > 0 and amount in asked[-1])
            page.locator('[data-ff360-offline-record] [data-ff360-sheet-print="58"]').click()
            slip = page.frame_locator('iframe[data-ff360-offline-print]').locator('body').inner_text(timeout=5000)
            ck(f'{width} the provisional slip prints', 'ليس فاتورة رسمية' in slip and 'POS-' in slip and amount in slip)
            page.screenshot(path=os.environ['FF_QA_SHOT'] + f'-{width}.png', full_page=True) if os.environ.get('FF_QA_SHOT') else None
            page.reload(); says('يعمل دون إنترنت')
            ck(f'{width} the sale survives another restart', 'بانتظار الإرسال: 1' in page.locator('#ff360OfflineCounts').inner_text())
            ck(f'{width} no sideways overflow', page.evaluate("()=>document.documentElement.scrollWidth<=innerWidth+1"))

            page.evaluate("()=>{const r=JSON.parse(localStorage.getItem('ff360-offline-ready'));r.prepared.at-=13*3600e3;localStorage.setItem('ff360-offline-ready',JSON.stringify(r))}"); page.reload(); says('انتهت صلاحية التجهيز'); page.wait_for_selector('[data-ff360-offline-record]', state='attached')
            ck(f'{width} an old preparation sells nothing but keeps the saved sale in sight', page.locator('[data-ff360-offline-item]').count() == 0 and page.locator('[data-ff360-offline-record]').count() == 1)
            page.evaluate("()=>localStorage.setItem('ff360-offline-ready','{\"v\":1,\"employee\":\"x\"}')"); page.reload(); page.wait_for_timeout(400)
            ck(f'{width} a damaged record shows the plain page', page.locator('#ff360OfflineSale').count() == 0 and page.locator('#ff360OfflineStart').count() == 0)

            page.evaluate("s=>localStorage.setItem('ff360-offline-ready',s)", saved); page.reload(); says('يعمل دون إنترنت')
            for i in range(5): unlock(page, '00000%d' % i); page.wait_for_function("()=>!document.getElementById('ff360OfflineUnlock').disabled")
            unlock(page); page.wait_for_function("()=>document.getElementById('ff360OfflinePinStatus').textContent.includes('15 دقيقة')&&!document.getElementById('ff360OfflineUnlock').disabled")
            ck(f'{width} five wrong tries close the screen for everyone', page.locator('[data-ff360-offline-item]').count() == 0 and 'بانتظار الإرسال: 1' in page.locator('#ff360OfflineCounts').inner_text())

            srv = up(port); page.goto(home, wait_until='domcontentloaded'); page.evaluate(SIGN_IN)
            page.wait_for_function("()=>document.getElementById('ff360OfflineCounts')?.textContent.includes('مؤكد: 1')")
            ck(f'{width} the signed-in page sends it once when the network returns', page.evaluate("()=>[__s.drafts.size,__s.invoices.size,__s.collections.size].join()") == '1,1,1' and page.evaluate("()=>[...__s.collections.values()][0].amount") == int(amount))
            page.wait_for_function(kept)
            page.evaluate("()=>{client.auth.getSession=async()=>({data:{session:null},error:Error('offline')});window.dispatchEvent(new Event('ff-luxe-session-reset'))}"); page.wait_for_timeout(200)
            ck(f'{width} a session that only failed to refresh keeps the device prepared', page.evaluate(kept) is not None)
            page.evaluate("()=>{client.auth.getSession=async()=>({data:{session:null},error:null});user=null;data={};window.dispatchEvent(new Event('ff-luxe-session-reset'))}"); page.wait_for_timeout(200)
            ck(f'{width} a sign-out forgets it', page.evaluate(kept) is None)
            ck(f'{width} no page errors {errors[:2]}', errors == [])
            down(srv); ctx.close()
    finally:
        browser.close()
print('checks', passed)
