"""The bar at the top of a phone stays small, and a long manager page can be moved through by its headings."""
import ast, os
from pathlib import Path
from playwright.sync_api import sync_playwright

root = Path(__file__).resolve().parents[1]
origin = 'https://freshfriesz.com'
tree = ast.parse((root / 'scripts/a06-navigation-qa.py').read_text(encoding='utf-8'))
fixture = next(ast.literal_eval(n.value) for n in tree.body if isinstance(n, ast.Assign) and any(getattr(t, 'id', '') == 'fixture' for t in n.targets))
kinds = {'.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.png': 'image/png'}
passed = 0

def ck(name, ok):
    global passed
    assert ok, name
    passed += 1
    print('PASS', name)

def serve(route):
    url = route.request.url
    if route.request.method == 'GET' and url.startswith(origin + '/'):
        file = (root / (url[len(origin):].split('?')[0].lstrip('/') or 'index.html')).resolve()
        if root in file.parents and file.is_file():
            return route.fulfill(status=200, content_type=kinds.get(file.suffix, 'application/octet-stream'), body=file.read_bytes())
    return route.abort()

BAR = "()=>{const b=document.getElementById('ffx-topbar'),t=b.querySelector('.ffx-top-intro strong');return {high:b.getBoundingClientRect().height,title:t.getBoundingClientRect().width,wide:document.documentElement.scrollWidth<=innerWidth+1}}"

with sync_playwright() as pw:
    path = os.environ.get('FF_QA_CHROME')
    browser = pw.chromium.launch(executable_path=path) if path else pw.chromium.launch(channel='chrome')
    for role in ('manager', 'cashier'):
        page = browser.new_page(viewport={'width': 390, 'height': 800}, service_workers='block', reduced_motion='reduce')
        page.set_default_timeout(10000)
        errors = []
        page.on('pageerror', lambda e: errors.append(str(e)))
        page.route('**/*', serve)
        page.goto(origin + '/')
        page.evaluate(fixture, role)
        page.evaluate("()=>window.dispatchEvent(new Event('ff-assembly-snapshot-success'))")
        page.wait_for_function("()=>getComputedStyle(document.getElementById('ffx-topbar')).display!=='none'")
        if role == 'manager':
            page.locator('#ff360-primary [data-module=inventory]').click()
            page.wait_for_selector('#ff360-home-button:not([hidden])')
        for width in (320, 360, 381, 390, 412, 430, 480, 570, 571, 768):
            page.set_viewport_size({'width': width, 'height': 800})
            page.wait_for_timeout(120)
            bar = page.evaluate(BAR)
            ck(f"{role} {width}: bar {round(bar['high'])}px, title on one readable line", bar['high'] <= 150 and bar['title'] >= 90 and bar['wide'])
        if role == 'manager':
            page.set_viewport_size({'width': 390, 'height': 800})
            jump = page.locator('[data-ff360-sections]')
            jump.locator('summary').click()
            names = jump.locator('button').all_text_contents()
            ck('the page lists its own sections once each', len(names) == len(set(names)) >= 6 and 'دفعات قاربت على الانتهاء' in names)
            jump.get_by_role('button', name='دفعات قاربت على الانتهاء').click()
            page.wait_for_timeout(200)
            spot = page.evaluate("()=>{const h=document.activeElement,r=h.getBoundingClientRect(),b=document.getElementById('ffx-topbar').getBoundingClientRect();return [h.textContent,r.top>=b.bottom,r.bottom<innerHeight/2]}")
            ck('a section opens under the bar, in sight', spot == ['دفعات قاربت على الانتهاء', True, True])
            ck('the list closes behind it', jump.get_attribute('open') is None)
            page.locator('#ff360-home-button').click()
            page.locator('#ff360-primary [data-module=operations]').click()
            ck('a page with one section has no list', page.locator('[data-ff360-sections]').count() == 0)
        if role == 'cashier':
            ck('the role is named in Arabic', 'كاشير' in page.locator('#metrics').inner_text() and 'cashier' not in page.locator('#metrics').inner_text())
        ck(f'{role}: no page errors {errors[:2]}', errors == [])
        page.close()
    browser.close()
print('checks', passed)
