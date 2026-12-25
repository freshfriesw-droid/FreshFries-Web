"""Typed text that was not saved is not lost by a reload, a sign-out or a page change without asking; saved text never asks."""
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

    def enter(role, width=390, height=844):
        page = browser.new_page(viewport={'width': width, 'height': height}, service_workers='block', reduced_motion='reduce')
        page.set_default_timeout(8000)
        page.errors = []
        page.on('pageerror', lambda e: page.errors.append(str(e)))
        page.route('**/*', serve)
        page.goto(origin + '/')
        page.evaluate('window.realRpc=rpc;0')  # the fixture replaces it
        page.evaluate(fixture, role)
        page.evaluate("window.dispatchEvent(new Event('ff-assembly-snapshot-success'))")
        page.wait_for_timeout(700)
        return page

    asked = []
    def watch(page, accept=False):
        asked.clear()
        page.answer = accept
        if not getattr(page, 'watched', False):
            page.watched = True
            page.on('dialog', lambda d: (asked.append(d.type), d.accept() if page.answer else d.dismiss()))
    def unload(page):
        return page.evaluate("(()=>{const e=new Event('beforeunload',{cancelable:true});window.dispatchEvent(e);return e.defaultPrevented})()")
    def note(page, text='نص لم يحفظ', inside='body', value=''):
        page.evaluate("""([inside,value])=>{document.getElementById('qaBox')?.remove();const s=document.createElement('section');s.id='qaBox';s.innerHTML='<textarea id=qaNote></textarea><button id=qaSave type=button>x</button>';document.querySelector(inside).prepend(s);qaNote.value=value;qaSave.onclick=()=>rpc(qaName).catch(()=>{});}""", [inside, value])
        page.locator('#qaNote').click()
        page.keyboard.type(text)

    for role in ('manager', 'customer_service', 'cashier', 'driver'):
        page = enter(role)
        watch(page)
        ck(role + ' nothing typed, nothing asked', not unload(page))
        note(page, inside='body')
        ck(role + ' reload asks', unload(page))
        page.evaluate("window.out=0;logoutBtn.onclick=()=>out++;logoutBtn.click()")
        ck(role + ' sign-out asks and can be refused', asked == ['confirm'] and page.evaluate('out') == 0, asked)
        page.answer = True
        page.evaluate('logoutBtn.click()')
        ck(role + ' sign-out goes on when agreed', page.evaluate('out') == 1 and not unload(page))
        ck(role + ' no page error', not page.errors, page.errors)
        page.close()

    page = enter('manager')
    watch(page)
    note(page); page.locator('#qaNote').fill('')
    ck('emptied text does not ask', not unload(page))
    note(page, 'x', value='قديم'); page.keyboard.press('Backspace')
    ck('text put back as it was does not ask', not unload(page))
    note(page); page.evaluate("qaBox.remove()")
    ck('a form that was closed does not ask', not unload(page))

    page.evaluate("window.reply='ok';rpc=realRpc;client={...client,rpc:async n=>reply==='ok'?{data:{saved:true}}:{error:{message:'no',code:'22023'},status:400}};0")
    for name, answer, want, label in (('ff41_case_transition', 'ok', False, 'a saved text does not ask'), ('ff41_case_transition', 'no', True, 'a refused save still asks'), ('ff41_case_list', 'ok', True, 'a read is not a save')):
        note(page)
        page.evaluate("([n,a])=>{window.qaName=n;reply=a}", [name, answer])
        page.locator('#qaSave').evaluate('b=>b.click()'); page.wait_for_timeout(150)
        ck(label, unload(page) == want)
    note(page)
    page.evaluate("window.qaName='ff41_case_transition';reply='ok';void rpc('ff38_heartbeat')"); page.wait_for_timeout(100)
    ck('background work is not a save', unload(page))

    view = lambda: page.evaluate("document.querySelector('#ff360-primary h1')?.textContent")
    page.evaluate("document.querySelector('#ffx-nav [data-key=\"approvals\"]').click()"); page.wait_for_timeout(200)
    first = view()
    note(page, inside='#ff360-primary'); asked.clear()
    page.evaluate("document.querySelector('#ffx-nav [data-key=\"home\"]').click()"); page.wait_for_timeout(150)
    ck('another page of the center asks', asked == ['confirm'] and view() == first and page.locator('#qaNote').input_value() != '', (asked, view()))
    page.go_back(); page.wait_for_timeout(250)
    ck('going back asks and stays', asked == ['confirm'] * 2 and view() == first and page.locator('#qaNote').count() == 1, (asked, view()))
    page.answer = True
    page.go_back(); page.wait_for_timeout(250)
    ck('going back works when agreed', view() != first and not unload(page), view())
    asked.clear(); note(page, inside='body')
    page.evaluate("document.querySelector('#ffx-nav [data-key=\"approvals\"]').click()"); page.wait_for_timeout(150)
    ck('text outside the page is kept without asking', asked == [] and page.locator('#qaNote').input_value() != '' and unload(page), asked)
    page.evaluate("window.dispatchEvent(new Event('ff-luxe-session-reset'))")
    ck('the next account is never asked about it', not unload(page))
    ck('no page error', not page.errors, page.errors)
    browser.close()
print('UNSAVED TEXT PASS', passed)
