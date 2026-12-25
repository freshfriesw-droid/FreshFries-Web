"""The manager sees every waiting decision on one page; the page only reads, and never shows a failed list as empty."""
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

    answers = """(cfg)=>{
      window.asked=[];
      const b=data.branches[0].id;
      const change=(id,status,at)=>({id,order_id:'o-'+id,status,reason:'سبب '+id,old_total:1000,new_total:1500,requested_at:at,old_items:[],new_items:[]});
      window.reply={
        ff50_visible_order_changes:()=>[change('new','requested','2026-12-24T10:00:00Z'),change('old','service_confirmed','2026-12-23T10:00:00Z'),change('done','completed','2026-12-22T10:00:00Z')],
        ff49_visible_transfers:()=>[],
        ff41_case_list:a=>a.p_status==='open'?{items:[{id:'c1',subject:'<img src=x onerror=alert(1)>',status:'open',priority:'high',branch_id:b,created_at:'2026-12-24T09:00:00Z'}],open_count:1,review_count:0}:{items:[],open_count:1,review_count:0}};
      window.ff360TasksWaiting=async()=>{asked.push('ff360_tasks_read');if(cfg.fail==='ff360_tasks_read')throw Error('offline');return []};
      rpc=async(name,args={})=>{asked.push(name);if(name===cfg.fail)throw Error('offline');if(cfg.slow)await new Promise(r=>setTimeout(r,cfg.slow));if(reply[name])return reply[name](args);return []};
      client={auth:{getSession:async()=>({data:{session:{access_token:'qa'}},error:null})},removeChannel:async()=>{}};const lines=(i)=>i?[]:cfg.closings??[];
      window.fetch=async(u,o)=>{const a=o?.body?JSON.parse(o.body):null;if(a?.action!=='financial_dev')throw Error('offline');asked.push('financial:'+a.command);if(cfg.fail==='closings')throw Error('offline');
       const ws=cfg.old?{desks:[]}:{desks:[],closings:lines(data.branches.findIndex(x=>x.id===a.branch_id)),rules:[]};return new Response(JSON.stringify({ok:true,result:{mode:'financial_development_only',branch_id:a.branch_id,workspace:ws}}),{status:200});};
      const badge=document.getElementById('ff61PendingBadge');ff61ManageShortcut.hidden=false;badge.textContent='2';
      if(cfg.badge===false)delete badge.dataset.read;else badge.dataset.read='';
    }"""

    def approvals(page):
        page.evaluate("document.querySelector('#ffx-nav [data-key=\"approvals\"]').click()")
        page.wait_for_timeout(300)

    box = lambda page, key: page.locator(f'[data-ff360-approvals="{key}"]')
    for width in (390, 1280):
        page = enter('manager', width)
        page.evaluate(answers, {})
        approvals(page)
        shell = page.locator('#ff360-primary')
        ck(f'{width} the page opens from the menu', shell.locator('h1').inner_text() == 'الاعتمادات المعلقة')
        marked = lambda: page.locator('#ffx-nav [aria-current]').evaluate_all('l=>l.map(e=>e.dataset.key)')
        ck(f'{width} the menu marks the page', marked() == ['approvals'], marked())
        ck(f'{width} order changes: only the waiting ones', box(page, 'changes').locator('strong').inner_text() == '2')
        rows = box(page, 'changes').locator('[data-ff360-approval-row]').all_inner_texts()
        ck(f'{width} oldest first', len(rows) == 2 and 'سبب old' in rows[0] and 'سبب new' in rows[1], rows)
        ck(f'{width} each row says what it waits for', 'بانتظار تعديل الفاتورة' in rows[0] and 'بانتظار موافقة الكاشير' in rows[1], rows)
        ck(f'{width} an empty list says so', box(page, 'transfer').locator('strong').inner_text() == '0' and 'لا شيء معلق' in box(page, 'transfer').inner_text())
        ck(f'{width} text from people is shown as text', '<img' in box(page, 'cases').inner_text() and box(page, 'cases').locator('img').count() == 0)
        ck(f'{width} join requests show a number only', box(page, 'applications').locator('strong').inner_text() == '2' and box(page, 'applications').locator('[data-ff360-approval-row]').count() == 0)
        ck(f'{width} total', 'المجموع: 5' in page.locator('[data-ff360-approvals-status]').inner_text())
        used = set(page.evaluate('asked'))
        writes = [n for n in used if any(w in n for w in ('confirm', 'decide', 'approve', 'transition', 'request', 'save'))]
        ck(f'{width} nothing is written', not writes, writes)
        ck(f'{width} no sideways scroll', page.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
        box(page, 'cases').locator('button').click()
        page.wait_for_timeout(300)
        ck(f'{width} a decision is taken on its own screen', page.locator('#ff41Panel').is_visible())
        page.go_back()
        page.wait_for_timeout(400)
        ck(f'{width} back returns to the page', shell.locator('h1').inner_text() == 'الاعتمادات المعلقة')
        page.locator('#ff360-home-button').click()
        page.wait_for_timeout(200)
        ck(f'{width} the menu marks home after leaving', marked() == ['home'], marked())
        ck(f'{width} no page error', not page.errors, page.errors)
        page.close()

    page = enter('manager')
    page.evaluate(answers, {'fail': 'ff49_visible_transfers', 'badge': False})
    approvals(page)
    ck('a failed list is not shown as empty', box(page, 'transfer').locator('strong').inner_text() == '—' and 'تعذر' in box(page, 'transfer').inner_text())
    ck('join requests not read yet are not zero', box(page, 'applications').locator('strong').inner_text() == '—')
    ck('the other lists still show', box(page, 'changes').locator('strong').inner_text() == '2')
    ck('the total says it is incomplete', 'غير مكتمل' in page.locator('[data-ff360-approvals-status]').inner_text())
    page.evaluate(answers, {})
    page.get_by_role('button', name='تحديث', exact=True).locator('visible=true').first.click()
    page.wait_for_timeout(300)
    ck('refresh reads again', 'المجموع: 5' in page.locator('[data-ff360-approvals-status]').inner_text())
    page.close()

    page = enter('manager')
    page.evaluate(answers, {})
    page.evaluate("reply.ff50_visible_order_changes=()=>Array.from({length:100},(_,i)=>({id:i,order_id:'o'+i,status:i<30?'requested':'completed',reason:'سبب',old_total:1,new_total:2,requested_at:'2026-12-24T10:00:00Z'}))")
    approvals(page)
    ck('a list cut by the server is a minimum, not a total', box(page, 'changes').locator('strong').inner_text() == '30+' and 'على الأقل' in page.locator('[data-ff360-approvals-status]').inner_text())
    ck('a long list is shortened and says so', box(page, 'changes').locator('[data-ff360-approval-row]').count() == 20 and 'مختصرة' in box(page, 'changes').inner_text())
    page.close()

    page = enter('manager')
    waiting = {'desk_code': 'qa_desk', 'business_date': '2026-12-24', 'closed_at': '2026-12-24T22:00:00Z', 'expected_cash': '22500', 'counted_cash': '22400', 'difference': '-100', 'difference_reason': 'QA short'}
    page.evaluate(answers, {'closings': [waiting]})
    approvals(page)
    ck('a closing with a difference waits for the manager', box(page, 'closings').locator('strong').inner_text() == '1' and 'QA short' in box(page, 'closings').inner_text() and '-100' in box(page, 'closings').inner_text())
    box(page, 'closings').locator('button').click()
    page.wait_for_timeout(300)
    ck('it opens the money module', page.locator('#ff360FinancialWorkspace').count() == 1)
    page.close()
    page = enter('manager')
    page.evaluate(answers, {'old': True})
    approvals(page)
    ck('an older server has no closing waiting', box(page, 'closings').locator('strong').inner_text() == '0')
    page.close()
    page = enter('manager')
    page.evaluate(answers, {'fail': 'closings'})
    approvals(page)
    ck('unread closings are not zero', box(page, 'closings').locator('strong').inner_text() == '—')
    page.close()

    page = enter('manager')
    page.evaluate(answers, {'slow': 600})
    approvals(page)
    page.evaluate("window.dispatchEvent(new Event('ff-luxe-session-reset'))")
    page.evaluate(fixture, 'cashier')
    page.evaluate("window.dispatchEvent(new Event('ff-assembly-snapshot-success'))")
    page.wait_for_timeout(1200)
    ck('a late answer never reaches the next account', page.locator('[data-ff360-approval-row]').count() == 0)
    ck('late answer: no page error', not page.errors, page.errors)
    page.close()

    for role in ('supervisor', 'customer_service', 'cashier', 'driver'):
        page = enter(role)
        ck(f'{role} has no such entry', page.locator('#ffx-nav [data-key="approvals"]').count() == 0)
        page.close()
    browser.close()
print('APPROVALS PASS', passed)
