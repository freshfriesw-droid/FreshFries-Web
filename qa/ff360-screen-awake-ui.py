"""F12: which screens ask the device to stay on. The real page with a counted stand-in for the device's own lock."""
import functools, http.server, os, pathlib, threading
from playwright.sync_api import sync_playwright

root = pathlib.Path(__file__).resolve().parents[1]
passed = 0

def ck(name, ok):
    global passed
    assert ok, name
    passed += 1
    print('PASS', name)

class Host(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a): pass

srv = http.server.ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(Host, directory=str(root))); srv.daemon_threads = True
threading.Thread(target=srv.serve_forever, daemon=True).start()
LOCK = """(()=>{window.__asked=0;window.__held=0;window.__refuse=false;window.__off=()=>{};
 Object.defineProperty(navigator,'wakeLock',{configurable:true,value:{request:async t=>{if(t!=='screen')throw Error(t);window.__asked++;if(window.__refuse)throw new DOMException('no','NotAllowedError');window.__held++;
  const l={released:false,release:async()=>{if(!l.released){l.released=true;window.__held--}}};window.__off=()=>l.release();return l}}});
 const every=window.setInterval;window.setInterval=(f,t,...a)=>every(f,t===5000?100:t,...a);
 window.__hidden=false;Object.defineProperty(document,'hidden',{get:()=>window.__hidden})})()"""
ROLE = """r=>{document.body.dataset.access=r?'staff':'locked';data=r?{role:r==='assembly'||r==='burger_kitchen'?'employee':r,branches:[],orders:[]}:null;ffV12AssemblyActive=r==='assembly';window.ffBurgerActive=()=>r==='burger_kitchen'}"""

with sync_playwright() as pw:
    path = os.environ.get('FF_QA_CHROME'); args = ['--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1']
    browser = pw.chromium.launch(executable_path=path, args=args) if path else pw.chromium.launch(channel='chrome', args=args)
    page = browser.new_page(); errors = []; page.on('pageerror', lambda e: errors.append(str(e))); page.add_init_script(LOCK)
    page.goto(f'http://127.0.0.1:{srv.server_address[1]}/index.html', wait_until='load')
    held = lambda: (page.wait_for_timeout(400), page.evaluate('()=>window.__held'))[1]
    ck('the sign-in screen may go dark', held() == 0 and page.evaluate('()=>window.__asked') == 0)
    for role in ('assembly', 'burger_kitchen', 'cashier'):
        page.evaluate(ROLE, role); ck(f'{role} stays on, asked once', held() == 1)
        page.evaluate(ROLE, None); ck(f'{role} is released after signing out', held() == 0)
    for role in ('driver', 'manager', 'supervisor', 'customer_service'):
        page.evaluate(ROLE, role); ck(f'{role} may go dark', held() == 0)
    page.evaluate(ROLE, 'assembly'); held()
    page.evaluate("()=>{window.__hidden=true;window.__off();document.dispatchEvent(new Event('visibilitychange'))}")
    asked = page.evaluate('()=>window.__asked'); ck('a hidden screen asks for nothing', held() == 0 and page.evaluate('()=>window.__asked') == asked)
    page.evaluate("()=>{window.__hidden=false;document.dispatchEvent(new Event('visibilitychange'))}"); ck('it stays on again when it comes back', held() == 1)
    page.evaluate("()=>{window.__refuse=true;window.__off()}"); ck('a refusal breaks nothing', held() == 0)
    page.evaluate("()=>{window.__refuse=false}"); ck('and is asked again', held() == 1)
    ck(f'no page errors {errors[:2]}', not errors)
    browser.close()
print('checks', passed)
