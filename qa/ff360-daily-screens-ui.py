"""Each account opens on its own work, the order form moves in three steps, and the manager home is one ordered page."""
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
        page.evaluate(fixture, role)
        page.evaluate("window.dispatchEvent(new Event('ff-assembly-snapshot-success'))")
        page.wait_for_timeout(700)
        return page

    def go(page, key):
        page.evaluate("k=>document.querySelector(`#ffx-nav [data-key=\"${k}\"]`).click()", key)
        page.wait_for_timeout(300)

    first = {'cashier': ('cashier', '#cashierOrders'), 'driver': ('driver', '#driverOffers'), 'customer_service': ('orders', '#staffOrders'), 'supervisor': ('orders', '#staffOrders')}
    bars = {'manager': ['home', 'orders', 'late', 'reports', 'more'], 'supervisor': ['orders', 'late', 'drivers', 'reports', 'more'],
            'customer_service': ['orders', 'new', 'late', 'customers', 'more'], 'cashier': ['cashier', 'burger', 'reservations', 'reports', 'more'],
            'driver': ['driver', 'offers', 'attendance', 'cases', 'more']}
    for width in (390, 1280):
        for role, (key, work) in first.items():
            page = enter(role, width)
            ck(f'{role} {width} opens on its work', page.evaluate("s=>{const r=document.querySelector(s).getBoundingClientRect();return r.height>0&&r.top<innerHeight}", work))
            ck(f'{role} {width} general dashboard is not in the way', page.locator('#ffx-dashboard').is_hidden() and page.locator('#metrics').is_hidden())
            ck(f'{role} {width} menu marks the open screen', page.locator(f'#ffx-nav [data-key="{key}"]').first.get_attribute('class').split()[-1] == 'active')
            floating = page.evaluate("['ff2','ff3','ff4','ff5','ff60'].filter(k=>document.getElementById(k+'-launch').getClientRects().length)")
            ck(f'{role} {width} no floating buttons', floating == [], floating)
            tools = page.locator('#ffx-nav [data-ffx-tool]').evaluate_all('l=>l.map(e=>e.dataset.ffxTool)')
            ck(f'{role} {width} follow-up panels are in the menu', tools == ['ff60-launch', 'ff5-launch', 'ff4-launch', 'ff3-launch'], tools)
            page.evaluate("document.querySelector('[data-ffx-tool=\"ff5-launch\"]').click()")
            ck(f'{role} {width} panel opens from the menu', page.locator('#ff5-modal').is_visible())
            page.locator('#ff5-close').click()
            go(page, 'home')
            ck(f'{role} {width} general dashboard still reachable', page.locator('#ffx-dashboard').is_visible() and page.locator('#metrics').is_visible())
            go(page, key)
            ck(f'{role} {width} back to work', page.locator('#ffx-dashboard').is_hidden() and page.locator(work).is_visible())
            if role == 'driver':
                ck(f'driver {width} attendance button is one tap away', page.locator('#clockInBtn').is_visible())
            if role in ('customer_service', 'supervisor'):
                go(page, 'late')
                ck(f'{role} {width} late orders list is shown', page.locator('#ffx-overdue').is_visible())
                go(page, 'drivers')
                ck(f'{role} {width} drivers list opens', page.locator('#driversRoster').evaluate("e=>!e.closest('.ff-menu-closed')&&e.closest('.card').getClientRects().length>0"))
            if width == 390:
                keys = page.locator('#ffx-mobile-nav button').evaluate_all('l=>l.map(e=>e.dataset.key)')
                ck(f'{role} bottom bar', [k for k in bars[role] if k in keys] == keys and keys[0] == key and keys[-1] == 'more', keys)
            ck(f'{role} {width} no sideways scroll and no page error', page.evaluate('document.documentElement.scrollWidth<=innerWidth+1') and not page.errors, page.errors)
            page.close()

        # Another account on the same page starts on its own screen, not the previous one.
        page = enter('cashier', width)
        page.evaluate("window.dispatchEvent(new Event('ff-luxe-session-reset'))")
        page.evaluate(fixture, 'customer_service')
        page.evaluate("window.dispatchEvent(new Event('ff-assembly-snapshot-success'))")
        page.wait_for_timeout(700)
        ck(f'{width} the next account opens on its own work', page.locator('#staffOrders').is_visible() and page.locator('#ffx-dashboard').is_hidden())
        page.close()

        # New order in three steps.
        page = enter('customer_service', width)
        go(page, 'new')
        step = lambda: page.locator('[data-ff-step]').get_attribute('data-ff-step')
        shown = lambda *ids: [page.locator('#' + i).is_visible() for i in ids]
        ck(f'{width} order starts with the customer', step() == '1' and shown('newBranch', 'newPhone', 'newArea', 'newItems', 'newFee', 'createBtn') == [True, True, True, False, False, False])
        ck(f'{width} order list is not above the form', page.locator('#staffOrders').is_hidden())
        nxt, back, said = page.locator('#ffOrderNext'), page.locator('#ffOrderBack'), page.locator('#ffbParseStatus')
        nxt.click()
        ck(f'{width} missing phone is named', step() == '1' and 'هاتف العميل' in said.inner_text())
        page.locator('#newPhone').fill('777000111')
        nxt.click()
        ck(f'{width} missing area is named', step() == '1' and 'المنطقة' in said.inner_text())
        page.locator('#newArea').fill('حدة')
        nxt.click()
        ck(f'{width} items come second', step() == '2' and shown('newPhone', 'ffbCart', 'createBtn') == [False, True, False])
        nxt.click()
        ck(f'{width} an empty order does not move on', step() == '2' and 'صنف' in said.inner_text())
        page.locator('[data-ff-order-step="3"]').click()
        ck(f'{width} review shows fee, notes and approval', shown('newFee', 'newNotes', 'newItems', 'createBtn', 'ffOrderNext') == [True, True, True, True, False])
        kept = page.evaluate("()=>[newPhone.value,newArea.value]")
        ck(f'{width} entries are kept between steps', kept == ['777000111', 'حدة'], kept)
        back.click()
        ck(f'{width} back returns one step', step() == '2')
        ck(f'{width} total stays on screen', page.evaluate("()=>{const r=ffOrderTotal.getBoundingClientRect(),n=document.querySelector('#ffx-mobile-nav').getBoundingClientRect();return r.top>0&&r.bottom<=(n.height?n.top:innerHeight)}"))
        page.locator('[data-ff-order-step="1"]').click()
        page.locator('#ffOrderMore > summary').click()
        ck(f'{width} optional details open on request', page.locator('#newFullAddress').is_visible())
        page.evaluate("window.ffbStartNewOrder()")
        ck(f'{width} a clean draft starts at the first step', step() == '1' and page.locator('#newPhone').input_value() == '')
        ck(f'{width} order form no page error', not page.errors, page.errors)
        page.close()

        # Manager home.
        page = enter('manager', width)
        home = page.locator('#ff360-primary')
        ck(f'manager {width} one header', home.locator('.ff360-header').count() == 0 and page.locator('#ffx-topbar').is_visible())
        order = page.evaluate("""()=>{const y=s=>document.querySelector('#ff360-primary '+s).getBoundingClientRect().top;return [y('h1'),y('.ff360-waiting'),y('[data-module]'),y('[data-ff360-live-metric]'),y('[data-ff360-branch-comparison]')]}""")
        ck(f'manager {width} order: waiting, units, indicators, comparison', order == sorted(order), order)
        tops = home.locator('[data-module]').evaluate_all("l=>l.map(e=>e.getBoundingClientRect().top)")
        ck(f'manager {width} twelve units start in the first screen', len(tops) == 12 and max(tops) < 844, tops)
        pick = home.locator('[data-ff360-branch]')
        value = pick.locator('option').nth(1).get_attribute('value')
        pick.select_option(value)
        ck(f'manager {width} branch choice is the shared one', page.locator('#ffx-branch').input_value() == value)
        waiting = home.locator('[data-ff360-waiting]').evaluate_all('l=>l.map(e=>e.dataset.ff360Waiting)')
        ck(f'manager {width} waiting list', waiting[:2] == ['late', 'orders'], waiting)
        groups = page.locator('#ffx-nav [data-ffx-group]').evaluate_all('l=>l.map(e=>e.dataset.ffxGroup)')
        ck(f'manager {width} ordered menu', groups == [g for g in ('home', 'orders', 'delivery', 'clients', 'menu_branches', 'staff', 'system') if g in groups] and groups[-1] == 'system', groups)
        ck(f'manager {width} system tools start folded', page.locator('#ffx-group-links-system').get_attribute('hidden') is not None)
        repeated = page.evaluate("()=>{const k=[...document.querySelectorAll('#ffx-nav [data-key]')].map(e=>e.dataset.key);return k.filter((x,i)=>k.indexOf(x)!==i)}")
        ck(f'manager {width} no entry is listed twice', repeated == [], repeated)
        home.locator('[data-ff360-waiting="orders"]').click()
        page.wait_for_timeout(300)
        ck(f'manager {width} waiting entry opens its list', page.locator('#staffOrders').is_visible())
        ck(f'manager {width} no sideways scroll and no page error', page.evaluate('document.documentElement.scrollWidth<=innerWidth+1') and not page.errors, page.errors)
        page.close()
    browser.close()
print('DAILY SCREENS PASS', passed)
