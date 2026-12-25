"""Alerts centre: what runs late or stopped, on one page. It only reads, and a failed list is never shown as empty."""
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
      document.getElementById('ff39InboxBtn').classList.remove('hidden');/* as after a real sign-in */
      window.asked=[];const b=data.branches[0].id;
      const a=(kind,severity,n,at)=>({kind,severity,order_id:'o'+n,order_number:'D-'+n,branch_id:b,title:'نوع '+kind,description:'وصف',since_at:at,age_minutes:40});
      const items=[a('delivery',3,1,'2026-12-24T10:00:00Z'),a('driver_offline',3,2,'2026-12-24T09:00:00Z'),a('waiting',2,3,'2026-12-24T08:00:00Z'),a('addition',2,4,'2026-12-24T07:00:00Z')];
      window.reply={ff40_operations_alerts:()=>({items:cfg.full?Array.from({length:50},(_,i)=>a('waiting',2,i+10,'2026-12-24T08:00:00Z')):items,count:4}),
        ff41_case_list:a=>a.p_status==='in_review'?{items:[{id:'c3',kind:'customer_complaint',subject:'شكوى أمس',status:'in_review',priority:'normal',branch_id:b,created_at:'2026-12-24T10:00:00Z'},{id:'c4',kind:'customer_complaint',subject:'شكوى الآن',status:'in_review',priority:'normal',branch_id:b,created_at:new Date().toISOString()}],open_count:3,review_count:2}:({items:[{id:'c1',subject:'<img src=x onerror=alert(1)>',status:'open',priority:'normal',branch_id:b,created_at:'2026-12-20T09:00:00Z'},{id:'c2',subject:'شكوى عاجلة',status:'open',priority:'high',branch_id:b,created_at:'2026-12-24T09:00:00Z'}],open_count:3,review_count:1}),
        ff39_inbox:()=>({items:[{id:'m',title:'رسالة',body:'نص سري',sender:'مرسل',created_at:'2026-12-24T09:00:00Z',requires_ack:true,priority:'normal'}],unread_count:1,pending_ack_count:1})};
      const task=(number,more)=>({id:'t'+number,number,title:'مهمة '+number,state:'working',branch_id:b,assignee_name:'سالم',due_at:'2026-12-24T09:00:00Z',overdue:false,blocked:null,priority:'T3',...more});
      reply.ff360_tasks_read=()=>({tasks:[task(1,{}),task(2,{overdue:true}),task(3,{blocked:'نقص مادة'})],total:3,manager:true});
      rpc=async(name,args={})=>{asked.push([name,args]);if(name===cfg.fail)throw Error('offline');return reply[name]?reply[name](args):[]};0
    }"""
    box = lambda page, key: page.locator(f'[data-ff360-approvals="{key}"]')
    total = lambda page: page.locator('[data-ff360-approvals-status]').inner_text()
    def bell(page):
        # The bell keeps opening the complaints window; its second button leads here.
        page.locator('#ffx-bell').click(); page.locator('#ffCaseOtherAlerts').click(); page.wait_for_timeout(350)
    for width in (390, 1280):
        page = enter('manager', width); page.evaluate(answers, {}); bell(page)
        ck(f'{width} the bell leads to the page', page.locator('#ff360-primary h1').inner_text() == 'مركز التنبيهات')
        ck(f'{width} the menu marks it', page.locator('#ffx-nav [aria-current]').evaluate_all('l=>l.map(e=>e.dataset.key)') == ['alerts'])
        ck(f'{width} orders split in two groups', [box(page, k).locator('strong').inner_text() for k in ('operations', 'delivery', 'cases', 'messages')] == ['2', '2', '4', '1'])
        said = box(page, 'cases').inner_text()
        ck(f'{width} a complaint not solved in its working day is late, a new one is not', 'شكوى أمس' in said and 'تجاوزت يوم العمل' in said and 'شكوى الآن' not in said, said)
        ck(f'{width} one read for both groups', [a[0] for a in page.evaluate('asked')].count('ff40_operations_alerts') == 1)
        rows = box(page, 'cases').locator('[data-ff360-approval-row]').all_inner_texts()
        ck(f'{width} urgent first, then the oldest', 'شكوى عاجلة' in rows[0] and '⚠️' in rows[0] and 'شكوى أمس' in rows[1] and '<img' in rows[2], rows)
        ck(f'{width} text from people is text', page.locator('#ff360-primary img[src=x]').count() == 0)
        ck(f'{width} a cut list says so', 'مختصرة' in box(page, 'cases').inner_text())
        ck(f'{width} message body is not shown', 'نص سري' not in page.locator('#ff360-primary').inner_text())
        ck(f'{width} total', 'المجموع: 11' in total(page), total(page))
        ck(f'{width} only late or stopped tasks', box(page, 'tasks').locator('strong').inner_text() == '2' and 'نقص مادة' in box(page, 'tasks').inner_text())
        reads = {a[0] for a in page.evaluate('asked')}
        ck(f'{width} nothing is written or marked read', not [n for n in reads if any(w in n for w in ('mark', 'send', 'save', 'transition', 'confirm'))], reads)
        ck(f'{width} no sideways scroll', page.evaluate('document.documentElement.scrollWidth<=innerWidth+1'))
        if width == 390 and os.environ.get('SHOT'): page.screenshot(path=os.environ['SHOT'], full_page=True)
        box(page, 'messages').locator('button').click(); page.wait_for_timeout(200)
        ck(f'{width} each group opens its page', page.locator('main[data-ff360-view=route]').count() == 1 and page.locator('#ff360-primary h1').inner_text() != 'مركز التنبيهات')
        ck(f'{width} no page error', not page.errors, page.errors)
        page.close()
    page = enter('manager'); page.evaluate(answers, {'fail': 'ff40_operations_alerts'}); bell(page)
    ck('a failed read is not an empty list', all('لا يعني ذلك أنها فارغة' in box(page, k).inner_text() for k in ('operations', 'delivery')) and 'غير مكتمل' in total(page), total(page))
    page.evaluate(answers, {'full': True}); page.locator('#ff360-primary').get_by_role('button', name='تحديث', exact=True).click(); page.wait_for_timeout(300)
    ck('at the limit of 50 both groups say at least', box(page, 'operations').locator('strong').inner_text() == '50+' and box(page, 'delivery').locator('strong').inner_text() == '0+' and 'على الأقل' in total(page), total(page))
    ck('no page error', not page.errors, page.errors); page.close()
    for role in ('customer_service', 'supervisor', 'cashier', 'driver'):
        page = enter(role); page.evaluate(answers, {})
        ck(role + ' has no alerts page', page.locator('#ffx-nav [data-key="alerts"]').count() == 0)
        page.locator('#ffx-bell').click(); page.wait_for_timeout(150)
        if page.locator('#ffCaseOtherAlerts').is_visible(): page.locator('#ffCaseOtherAlerts').click(); page.wait_for_timeout(150)
        ck(role + ' bell works as before', page.locator('[data-ff360-approvals]').count() == 0 and not page.errors, page.errors)
        page.close()
    browser.close()
print('ALERTS CENTRE PASS', passed)
