"""Tasks centre page: what each account can do, unsaved text, a lost answer and an account change. The rules themselves are tested in the database."""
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

    fake = """(cfg)=>{
      window.sent=[];window.me=user.id;
      const base={id:'t1',number:7,version:3,title:'فحص <b>الزيت</b>',kind:'TK05',priority:'T3',state:cfg.state,branch_id:null,assignee:cfg.mine?me:'u2',assignee_name:'المكلف',verifier:cfg.judge?me:null,verifier_name:null,created_at:'2026-12-24T09:00:00Z',due_at:'2027-01-10T09:00:00Z',asked_due:cfg.asked||null,submitted_at:null,ended_at:cfg.ended||null,blocked:null,overdue:false,met:1,total:2,parent:null,waits_for:cfg.waits||[]};
      window.lose=0;window.fail=false;
      rpc=async(name,a={})=>{
        if(!name.startsWith('ff360_task'))return [];
        if(name==='ff360_task_command'){sent.push(a);if(lose){lose--;throw Error('no answer')}if(window.refuse)throw Object.assign(Error('تغيرت المهمة'),{code:'PT409'});return {saved:true,recovered:false,id:'t1',number:7,version:4,state:'working'}}
        if(fail)throw Error('offline');if(window.slow)await new Promise(r=>setTimeout(r,slow));
        if(a.p_task)return {manager:data.role==='manager',task:{...base,description:'الوصف',source:'',criteria:['أول','ثان'],met_list:[1],history:[{command:'create',note:'',at:base.created_at,by:'المدير',before:{},after:{}}]}};
        return {tasks:a.p_view==='open'?[base]:[],total:a.p_view==='open'?1:0,manager:data.role==='manager',now:'2026-12-25T00:00:00Z',people:data.role==='manager'?[{id:me,name:'أنا',role:'manager'},{id:'u2',name:'المكلف',role:'cashier'},{id:'u3',name:'التجميع',role:'assembly'}]:null,branches:data.role==='manager'?[]:null};
      };
    }"""
    D = '#ff360Tasks'
    said = lambda page: page.locator(D + ' [role=status]').inner_text()
    def press(page, name):
        page.locator(D).get_by_role('button', name=name, exact=True).first.click()
        page.wait_for_timeout(150)
    def show(role, cfg, width=390):
        page = enter(role, width)
        page.evaluate(fake, cfg)
        page.evaluate("document.querySelector('#ffx-nav [data-key=\"tasks\"]').click()")
        page.wait_for_timeout(250)
        return page
    actions = lambda page: page.locator(D + ' .note select').first.locator('option').evaluate_all('l=>l.map(o=>o.value)') if page.locator(D + ' .note select').count() else []

    for role in ('manager', 'supervisor', 'customer_service', 'cashier', 'driver'):
        page = show(role, {'state': 'working', 'mine': role != 'manager'})
        ck(role + ' opens the page', page.locator(D).is_visible() and page.locator(D + ' [data-ff360-task]').count() == 1)
        ck(role + ' only the manager assigns', page.locator(D).get_by_role('button', name='مهمة جديدة').count() == (role == 'manager'))
        page.close()

    for name, role, cfg, want in (
        ('assignee at work', 'cashier', {'state': 'working', 'mine': True}, ['progress', 'submit', 'block', 'extend']),
        ('assignee after submitting', 'cashier', {'state': 'submitted', 'mine': True}, []),
        ('verifier', 'customer_service', {'state': 'submitted', 'judge': True}, ['close', 'return']),
        ('verifier before the result', 'customer_service', {'state': 'working', 'judge': True}, []),
        ('manager on an extension', 'manager', {'state': 'working', 'asked': '2027-01-12T09:00:00Z'}, ['refuse_extension', 'move', 'reassign', 'cancel']),
        ('manager after the end', 'manager', {'state': 'closed', 'ended': '2026-12-24T10:00:00Z'}, ['reopen'])):
        page = show(role, cfg)
        press(page, 'فتح')
        ck(name, actions(page) == want, actions(page))
        ck(name + ': text stays text', page.locator(D + ' h2 b').count() == 0 and not page.errors, page.errors)
        page.close()

    page = show('cashier', {'state': 'accepted', 'mine': True, 'waits': [{'id': 'x', 'number': 3}]})
    press(page, 'فتح')
    ck('no start while it waits for another task', page.locator(D).get_by_role('button', name='بدء التنفيذ').count() == 0 and '#3' in page.locator(D).inner_text())
    page.close()

    page = show('manager', {'state': 'working'})
    press(page, 'مهمة جديدة')
    field = lambda text: page.locator(D).get_by_label(text).first
    ck('assembly screen is not offered', 'التجميع' not in field('المكلف').inner_text())
    press(page, 'إسناد المهمة')
    ck('empty form is explained and not sent', 'عنوان' in said(page) and page.evaluate('sent.length') == 0)
    field('العنوان').fill('مهمة للتجربة'); field('شروط القبول').fill(' شرط أول \n\nشرط ثان '); field('المكلف').select_option('u2'); field('الموعد').fill('2027-02-01T10:30')
    questions = []
    page.once('dialog', lambda d: (questions.append(d.message), d.dismiss()))
    press(page, 'رجوع')
    ck('leaving unsaved text asks first', len(questions) == 1 and field('العنوان').input_value() == 'مهمة للتجربة')
    page.once('dialog', lambda d: (questions.append(d.message), d.dismiss()))
    page.keyboard.press('Escape'); page.wait_for_timeout(150)
    ck('Escape asks too', len(questions) == 2 and page.locator(D).is_visible())
    page.evaluate('lose=1'); press(page, 'إسناد المهمة')
    ck('a lost answer keeps the text', 'لم يصل تأكيد' in said(page) and field('العنوان').input_value() == 'مهمة للتجربة')
    press(page, 'إسناد المهمة')
    sent = page.evaluate('sent')
    ck('the retry is the same request', len(sent) == 2 and sent[0] == sent[1], sent)
    ck('what is sent', sent[0]['p_command'] == 'create' and sent[0]['p_task'] is None and sent[0]['p_input']['criteria'] == ['شرط أول', 'شرط ثان'] and sent[0]['p_input']['due_at'] == '2027-02-01T10:30:00+03:00' and sent[0]['p_input']['verifier'] is None, sent[0])
    ck('then the saved task opens', 'رقم 7' in said(page))
    page.close()

    page = show('cashier', {'state': 'working', 'mine': True})
    press(page, 'فتح')
    page.locator(D + ' .note select').first.select_option('submit'); page.locator(D + ' .note textarea').fill('تم'); press(page, 'تنفيذ')
    ck('no submission with an open criterion', page.evaluate('sent.length') == 0 and 'شروط القبول كلها' in said(page), said(page))
    page.locator(D + ' input[type=checkbox]').nth(1).check(); page.locator(D + ' .note select').first.select_option('progress'); page.evaluate('refuse=true'); press(page, 'تنفيذ')
    ck('a refusal is shown and the choice stays', 'تغيرت' in said(page) and page.locator(D + ' input[type=checkbox]').nth(1).is_checked())
    page.evaluate('refuse=false'); press(page, 'تنفيذ')
    ids = page.evaluate('sent.map(x=>x.p_request)')
    ck('a new try after a refusal is a new request', len(set(ids)) == 2 and page.evaluate('sent.at(-1).p_input.met') == [1, 2], ids)
    page.close()

    page = show('manager', {'state': 'working'})
    page.evaluate('fail=true'); press(page, 'تحديث')
    ck('a failed list is not shown as empty', 'تعذرت' in said(page) and 'لا توجد' not in said(page))
    page.evaluate('fail=false;slow=500'); press(page, 'تحديث')
    page.evaluate("window.dispatchEvent(new Event('ff-luxe-session-reset'));user={id:'other-account'};data={...data,role:'cashier'};window.dispatchEvent(new Event('ff-assembly-snapshot-success'))")
    page.wait_for_timeout(900)
    ck('nothing of the first account stays', not page.locator(D).is_visible() and page.locator(D + ' [data-ff360-task]').count() == 0 and not page.errors, page.errors)
    page.close()

    for width in (390, 1280):
        page = show('manager', {'state': 'submitted'}, width)
        alert = page.locator('#ff360TasksAlert').text_content()
        ck(f'{width} what waits for me is counted', alert == 'المهام: 1', alert)
        press(page, 'فتح')
        ck(f'{width} no sideways scroll', page.evaluate("(()=>{const d=document.getElementById('ff360Tasks');return d.scrollWidth<=d.clientWidth+1&&document.documentElement.scrollWidth<=innerWidth+1})()"))
        page.close()
    browser.close()
print('TASKS PASS', passed)
