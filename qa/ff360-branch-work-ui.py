"""Branch work page: who sees what, one saving for one press, unsaved text, hidden until the server has it. The rules themselves are tested in the database."""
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

# The answers have the fields of ff360_branch_board as captured from the isolated database.
fake = """(cfg)=>{
  window.sent=[];window.lose=0;const old=rpc,T='2026-12-25T09:00:00Z',b=[{id:'b1',name:'القاهرة'},{id:'b2',name:'سام مول'},{id:'b3',name:'الخمسين'}];
  const me={role:data.role,duty:cfg.duty||null,branch_id:cfg.duty==='branch_manager'?'b1':null,desk:cfg.desk||null,desk_branch:cfg.desk?'b1':null,attendance_branches:cfg.duty?b.slice(0,1):[],branches:b,rules:{large_order_min:25000,spend_branch_manager:10000,spend_executive_director:50000},can_start_shift:!!cfg.desk,shift_float:'20000',waiting:{compensations:cfg.duty?1:0,spends:0,leaves:0}};
  const boards={me,
   held:{orders:[{id:'o1',order_number:12,branch:'القاهرة',deliver_at:T,value:'30000',fee:'500',advance:'0',hold:'advance',can_confirm:true,can_release:false}],bookings:[]},
   compensations:{day:'2026-12-25',total:'0',codes:[],cases:[{id:'c1',subject:'<b>ناقص</b>',description:'وصف',branch:'القاهرة',safety:null,created_at:T}],rows:[{id:'m1',state:'pending',subject:'خطأ',branch:'القاهرة',value:'4500',items:'طلب',reason:'خطأ كامل',requested_by:'موظف',requested_at:T,can_decide:!!cfg.duty}]},
   handovers:{due:[],done:[]},money:{day:'2026-12-25',limit:'10000',used:'0',shifts:[{id:'s1',branch_id:'b1',desk:'cairo_first'}],spends:[],closings:[],starts:[]},
   leaves:{business_day:'2026-12-25',rows:[],staff:[]},attendance:{day:'2026-12-25',business_day:'2026-12-25',month:'2026-12-01',rows:[],can_approve_month:false},duties:{duties:[],accounts:[],employees:[]}};
  rpc=async(name,a={})=>{
   if(cfg.missing&&name.startsWith('ff360_branch_')&&name!=='ff360_branch_manager_overview')throw Object.assign(Error('no function'),{code:'PGRST202'});
   if(name==='ff360_branch_board'){if(window.fail)throw Error('offline');return boards[a.p_view];}
   if(name==='ff360_branch_command'){sent.push(a);if(window.refuse)throw Object.assign(Error('رفض الخادم'),{code:'22023'});if(lose){lose--;throw Error('no answer');}return {saved:true,action:a.p_action,state:'approved',hold:null};}
   return old(name,a);};
}"""
D = '#ff360BranchWork'

with sync_playwright() as pw:
    path = os.environ.get('FF_QA_CHROME')
    browser = pw.chromium.launch(executable_path=path) if path else pw.chromium.launch(channel='chrome')

    def enter(role, cfg, width=390):
        page = browser.new_page(viewport={'width': width, 'height': 844}, service_workers='block', reduced_motion='reduce')
        page.set_default_timeout(8000)
        page.errors = []
        page.on('pageerror', lambda e: page.errors.append(str(e)))
        page.route('**/*', serve)
        page.goto(origin + '/')
        page.evaluate(fixture, role)
        page.evaluate(fake, cfg)
        page.evaluate("document.body.dataset.access='';")
        page.wait_for_timeout(100)
        page.evaluate("document.body.dataset.access='staff';window.dispatchEvent(new Event('ff-assembly-snapshot-success'))")
        page.wait_for_timeout(500)
        return page

    said = lambda page: page.locator(D + ' > [role=status]').inner_text()
    def show(role, cfg, width=390):
        page = enter(role, cfg, width)
        page.evaluate("document.getElementById('ff360BranchWorkOpen').click()")
        page.wait_for_timeout(300)
        return page
    def press(page, name):
        page.locator(D).get_by_role('button', name=name, exact=True).first.click()
        page.wait_for_timeout(250)
    tabs = lambda page: page.locator(D + ' > .actions').first.locator('button').all_inner_texts()[:-1]

    page = enter('manager', {'missing': True})
    ck('hidden until the server has it', page.locator('#ff360BranchWorkOpen').evaluate('e=>e.hidden') and page.locator('#ff360DeliverAt').count() == 0 and not page.locator('#ff360BranchWorkAlert').is_visible())
    ck('orders go out without a time then', page.evaluate('Object.keys(ff360DeliverAt()).length') == 0)
    page.close()

    for name, role, cfg, want in (
        ('manager', 'manager', {'duty': 'manager'}, ['الطلبات الكبيرة والمسبقة', 'تحصيل الموصلين', 'الشكاوى والتعويضات', 'بلاغ خطر', 'الصرف والصناديق', 'الحضور اليومي', 'الإجازات والاستئذان', 'المهام الإدارية والحدود']),
        ('cashier', 'cashier', {'desk': 'cairo_first'}, ['الطلبات الكبيرة والمسبقة', 'بداية ورديتي', 'تحصيل الموصلين', 'بلاغ خطر', 'الإجازات والاستئذان']),
        ('customer service', 'customer_service', {}, ['الطلبات الكبيرة والمسبقة', 'الشكاوى والتعويضات', 'بلاغ خطر', 'الإجازات والاستئذان']),
        ('driver', 'driver', {}, ['الإجازات والاستئذان'])):
        page = show(role, cfg)
        ck(name + ' sees only its own parts', tabs(page) == want, tabs(page))
        for t in want:
            press(page, t)
            box = page.locator(D)
            ck(f'{name}: {t}', 'تعذرت القراءة' not in said(page) and 'undefined' not in box.inner_text() and box.evaluate('e=>e.scrollWidth-e.clientWidth') < 3 and not page.errors, (said(page), page.errors))
        page.close()

    page = show('cashier', {'desk': 'cairo_first'})
    press(page, 'بداية ورديتي')
    page.locator(D + ' input').first.fill('١٩٬٠٠٠')
    press(page, 'فتح الوردية')
    ck('a difference needs its reason', page.evaluate('sent.length') == 0 and 'السبب' in said(page))
    page.locator(D + ' textarea').fill('نقص من الأمس')
    page.evaluate('lose=1')
    press(page, 'فتح الوردية')
    ck('a lost answer keeps the text', 'لم يصل تأكيد' in said(page) and page.locator(D + ' textarea').input_value() == 'نقص من الأمس')
    press(page, 'فتح الوردية')
    sent = page.evaluate('sent')
    ck('the same request is asked again', len(sent) == 2 and sent[0]['p_request'] == sent[1]['p_request'] and sent[1]['p_input'] == {'counted': '19000', 'reason': 'نقص من الأمس'}, sent)
    page.close()

    page = show('cashier', {'desk': 'cairo_first'})
    press(page, 'تأكيد الفرع واستلام المقدم')
    ck('half of the items is proposed', page.locator(D + ' .note input').first.input_value() == '15000')
    page.evaluate('refuse=true')
    press(page, 'تأكيد الاستلام')
    first = page.evaluate('sent[0].p_request')
    ck('the reason of a refusal is shown', 'رفض الخادم' in said(page))
    page.evaluate('refuse=false')
    press(page, 'تأكيد الاستلام')
    ck('a new request after a refusal', page.evaluate('sent[1].p_request') != first)
    page.close()

    page = show('cashier', {'duty': 'branch_manager', 'desk': 'cairo_second'})
    ck('a waiting decision opens first', 'طلبات تنتظر القرار' in page.locator(D).inner_text() and page.locator(D + ' b b').count() == 0)
    page.locator(D).get_by_role('button', name='رفض', exact=True).click()
    page.locator(D + ' .note textarea').fill('غير مستحق')
    asked = []
    page.once('dialog', lambda d: (asked.append(d.message), d.dismiss()))
    press(page, 'إغلاق')
    ck('unsaved text is not lost', len(asked) == 1 and page.locator(D).is_visible())
    page.evaluate("user={id:'other'};document.body.dataset.access='';document.body.dataset.access='staff'")
    page.wait_for_timeout(300)
    ck('another account finds it closed', not page.locator(D).is_visible() and page.locator(D + ' .item').count() == 0)
    page.close()

    page = enter('customer_service', {})
    page.evaluate("document.querySelector('#ff360DeliverAt input').value='2026-12-30T18:00'")
    ck('Yemen time is sent', page.evaluate('ff360DeliverAt().p_deliver_at') == '2026-12-30T15:00:00.000Z')
    ck('the current limit is used', page.evaluate('ff360LargeOrderMin()') == 25000)
    page.evaluate('ffbStartNewOrder()')
    ck('a new draft has no old time', page.evaluate('Object.keys(ff360DeliverAt()).length') == 0)
    page.close()
    browser.close()
print(passed, 'checks passed')
