"""The manager searches items, customers, staff and complaints from the home page; it only reads, only when asked."""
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

    answers = """()=>{
      window.asked=[];window.fail='';window.wait=0;
      const many=Array.from({length:9},(_,i)=>({user_id:'u'+i,name:'سائق رقم '+i,role:'driver',active:i!==3,branches:[]}));
      rpc=async(name,args={})=>{asked.push([name,args]);if(wait)await new Promise(r=>setTimeout(r,wait));if(name===fail)throw Error('x');
        if(name==='ff51_manager_catalog')return {categories:[{id:'g',name:'البطاطس'}],items:[{id:'1',category_id:'g',name:'تشكن فرايز كبير',price:1500,active:true,parser_aliases:['Chicken Fries']},{id:'2',category_id:'g',name:'تشكن فرايز',price:1000,active:true},{id:'3',category_id:'g',name:'بيبسي',price:300,active:false}],offers:[{id:'4',name:'عرض العائلة',price:5000,active:true}]};
        if(name==='ff51_customer_directory')return args.p_query.includes('777')?[{phone:'777000111',name:'<img src=x onerror=boom()>',area:'حدة',orders_count:3}]:[];
        if(name==='ff38_admin_staff_list')return many;
        if(name==='ff41_case_list')return {items:[{id:'c1',subject:'تأخر الطلب',status:'open',order_number:'D-55',creator:'سالم'}],open_count:1,review_count:0};
        return null};0
    }"""
    page = enter('manager')
    page.evaluate(answers)
    page.evaluate("document.querySelector('#ffx-nav [data-key=\"approvals\"]').click()"); page.wait_for_timeout(100)
    page.evaluate("document.querySelector('#ffx-nav [data-key=\"home\"]').click()"); page.wait_for_timeout(300)
    box = page.locator('[data-ff360-wider]')
    search = page.locator('[data-ff360-search]')
    names = {'ff51_manager_catalog', 'ff51_customer_directory', 'ff38_admin_staff_list', 'ff41_case_list'}
    group = lambda key: box.locator(f'[data-ff360-wider-group={key}]')
    def find(text):
        search.fill(text); page.evaluate('asked.length=0'); box.locator('button').first.click(); page.wait_for_timeout(150)
    ck('nothing offered before typing', not box.is_visible())
    page.evaluate('asked.length=0'); search.fill('ت')
    ck('one letter is not enough', not box.is_visible())
    search.fill('تشكن'); page.wait_for_timeout(200)
    ck('typing reads nothing', box.is_visible() and not names & {a[0] for a in page.evaluate('asked')})
    find('تِشكن فرايز')
    ck('each list read once', sorted(a[0] for a in page.evaluate('asked') if a[0] in names) == sorted(names), page.evaluate('asked'))
    ck('the exact name comes first', group('catalog').locator('button b').all_text_contents() == ['تشكن فرايز', 'تشكن فرايز كبير'])
    ck('empty lists say so', 'لا نتائج' in group('cases').inner_text())
    find('chicken'); ck('other approved names', group('catalog').locator('button').count() == 1)
    find('بيبسي'); ck('a stopped item is marked', 'موقوف' in group('catalog').inner_text())
    find('سائق'); ck('long lists are cut and say so', group('team').locator('button').count() == 6 and '6 من 9' in group('team').inner_text(), group('team').inner_text())
    find('d-٥٥'); ck('order number inside complaints, any digits', group('cases').locator('button').count() == 1)
    find('٧٧٧'); ck('customer by phone, digits sent as western', group('customers').locator('button').count() == 1 and ['ff51_customer_directory', {'p_query': '777', 'p_limit': 7}] in page.evaluate('asked'))
    find(' أحمد '); ck('a customer name is sent as typed', ['ff51_customer_directory', {'p_query': 'أحمد', 'p_limit': 7}] in page.evaluate('asked')); find('777')
    ck('a name is text, never markup', box.locator('img').count() == 0 and '<img' in group('customers').inner_text())
    page.evaluate("fail='ff51_customer_directory'"); find('777')
    ck('a failed list is not an empty one', 'لا يعني' in group('customers').inner_text() and 'لم تُقرأ 1' in box.locator('[role=status]').inner_text())
    page.evaluate("fail='';wait=400"); search.fill('777'); box.locator('button').first.click(); search.fill('بيبسي'); page.wait_for_timeout(700)
    ck('an old answer never appears under new text', box.locator('[data-ff360-wider-group]').count() == 0)
    page.evaluate('wait=0'); search.press('Enter'); page.wait_for_timeout(150)
    ck('Enter searches', group('catalog').locator('button').count() == 1)
    search.fill('x' * 81); ck('too long is not offered', not box.is_visible())
    opened = [('777', 'customers', "document.getElementById('ff51CustomerSearch').value==='777000111'"), ('سائق رقم 4', 'team', "document.getElementById('ffA05StaffSearch').value==='سائق رقم 4'"), ('تأخر', 'cases', "asked.some(a=>a[0]==='ff41_case_detail')"), ('بيبسي', 'catalog', 'true')]
    for text, key, test in opened:
        find(text); group(key).locator('button').first.click(); page.wait_for_timeout(500)
        ck('opens ' + key, page.evaluate(test) and page.locator('[data-ff360-wider]').count() == 0, page.evaluate('JSON.stringify(asked)')[:300])
        page.evaluate("document.querySelector('#ffx-nav [data-key=\"home\"]').click()"); page.wait_for_timeout(250)
    writes = [a for a in page.evaluate('asked') if any(w in a[0] for w in ('save', 'set_', 'create', 'submit', 'transition'))]
    ck('it only reads', not writes, writes)
    ck('no sideways scroll', page.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
    find('تشكن'); box.scroll_into_view_if_needed(); page.screenshot(path=os.environ['SHOT']) if os.environ.get('SHOT') else None
    ck('no page error', not page.errors, page.errors)
    browser.close()
print('WIDER SEARCH PASS', passed)
