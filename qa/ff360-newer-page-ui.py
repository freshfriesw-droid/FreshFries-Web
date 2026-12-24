"""F12: a page left open says when a newer one is published. The real page on a local server; nothing else is reachable."""
import http.server, os, pathlib, threading
from playwright.sync_api import sync_playwright

root = pathlib.Path(__file__).resolve().parents[1]
real = (root / 'index.html').read_text(encoding='utf-8')
served = {'text': real, 'status': 200, 'hits': 0}
NOTE = '#ff360NewerPage'
passed = 0

def ck(name, ok):
    global passed
    assert ok, name
    passed += 1
    print('PASS', name)

class Host(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        path = self.path.split('?')[0]
        if path == '/':
            served['hits'] += 1
            status, body, kind = served['status'], served['text'].encode(), 'text/html; charset=utf-8'
        else:
            file = (root / path.lstrip('/')).resolve()
            ok = root in file.parents and file.is_file() and path != '/sw.js'
            status, body, kind = (200, file.read_bytes(), 'text/javascript' if file.suffix in ('.js', '.mjs') else 'text/css' if file.suffix == '.css' else 'application/octet-stream') if ok else (404, b'', 'text/plain')
        self.send_response(status); self.send_header('Content-Type', kind); self.send_header('Content-Length', str(len(body))); self.end_headers()
        try: self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError): pass

srv = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Host); srv.daemon_threads = True
threading.Thread(target=srv.serve_forever, daemon=True).start()
home = f'http://127.0.0.1:{srv.server_address[1]}/'
changed = real.replace('</script></body></html>', '/* newer */</script></body></html>')
assert changed != real

with sync_playwright() as pw:
    path = os.environ.get('FF_QA_CHROME'); args = ['--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1']
    browser = pw.chromium.launch(executable_path=path, args=args) if path else pw.chromium.launch(channel='chrome', args=args)
    for width in (390, 1280):
        page = browser.new_context(viewport={'width': width, 'height': 800}).new_page(); page.set_default_timeout(15000)
        errors = []; page.on('pageerror', lambda e: errors.append(str(e)))
        # Moves only the page's own clock; the look runs when the screen comes back in front.
        page.add_init_script("(()=>{const real=Date.now.bind(Date);window.__skip=0;Date.now=()=>real()+window.__skip})()")
        served.update(text=real, status=200)
        page.goto(home, wait_until='load'); page.wait_for_timeout(500)
        def look(hours, asks=True):
            before = served['hits']
            page.evaluate("h=>{window.__skip+=h*3600e3;document.dispatchEvent(new Event('visibilitychange'))}", hours)
            page.wait_for_timeout(1500)
            ck(f'{width} the server was {"asked once" if asks else "not asked"}', served['hits'] - before == (1 if asks else 0))
        shown = lambda: page.locator(NOTE).count() == 1 and page.locator(NOTE).is_visible()
        served['text'] = changed
        look(1, asks=False)
        served['text'] = real
        look(4); ck(f'{width} the same page says nothing', not shown())
        served.update(text='<html><body>Wi-Fi sign-in<script>1</script></body></html>')
        look(5); ck(f'{width} another page in its place says nothing', not shown())
        served.update(text=changed, status=503)
        look(5); ck(f'{width} a failing server says nothing', not shown())
        served.update(status=200)
        page.evaluate("()=>{window.__same=1;document.getElementById('email').value='typed'}")
        look(5); ck(f'{width} a newer page is announced', shown() and 'نسخة أحدث' in page.locator(NOTE).inner_text())
        ck(f'{width} nothing reloads by itself', page.evaluate("()=>window.__same===1&&document.getElementById('email').value==='typed'"))
        ck(f'{width} the notice fits the screen', page.evaluate("()=>{const r=document.getElementById('ff360NewerPage').getBoundingClientRect();return r.left>=0&&r.right<=innerWidth&&r.bottom<=innerHeight&&r.height<160}"))
        page.evaluate("()=>{document.body.dataset.access='staff';document.getElementById('loginOverlay').classList.add('hidden')}"); page.wait_for_timeout(100)
        ck(f'{width} it stays in sight after signing in', shown())
        if os.environ.get('FF_QA_SHOT'): page.screenshot(path=os.environ['FF_QA_SHOT'] + f'-{width}.png')
        look(5, asks=False)
        page.locator(NOTE + ' button').nth(1).click(); ck(f'{width} later closes it', not shown())
        look(0.5, asks=False)
        look(1); ck(f'{width} later reminds after an hour', shown())
        page.locator(NOTE + ' button').first.click(); page.wait_for_function("()=>window.__same===undefined&&document.readyState==='complete'")
        page.wait_for_timeout(500); look(5); ck(f'{width} after the update nothing is left to say', not shown())
        ck(f'{width} no page errors {errors[:2]}', not errors)
    browser.close()
print('checks', passed)
