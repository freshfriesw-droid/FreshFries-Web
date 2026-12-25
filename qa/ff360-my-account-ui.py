"""Own password and other devices: the current password is required, nothing stays in the page, and a failure is said plainly. No real account is used."""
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

    fake = """()=>{
      window.calls=[];window.fail={};
      const answer=(name,data)=>fail[name]?{data:{},error:fail[name]}:{data,error:null};
      const quiet={on(){return quiet},subscribe(){return quiet}};
      client={channel:()=>quiet,removeChannel:async()=>{},rpc:async()=>({data:null,error:{message:'none'}}),auth:{getUser:async()=>answer('getUser',{user:{id:user.id,email:'person@users.freshfriesz.com'}}),
        updateUser:async a=>{calls.push(['update',a]);if(window.slow)await new Promise(r=>setTimeout(r,slow));return answer('update',{user:{id:user.id}})},
        signOut:async a=>{calls.push(['out',a.scope]);return answer('out',{})},onAuthStateChange(){},getSession:()=>new Promise(()=>{})}};
      window.supabase={createClient:(u,k,o)=>{if(o.auth.persistSession)return client;/* the page's own start */calls.push(['client',o.auth.persistSession,o.auth.storageKey]);return {auth:{signInWithPassword:async c=>{calls.push(['check',c]);return answer('check',{user:{id:window.other||user.id}})},signOut:async a=>{calls.push(['checkOut',a.scope]);return {error:null}}}}}};
    }"""
    said = lambda page: page.locator('#ff360MyAccount [role=status]').text_content()
    def account(role):
        page = enter(role)
        page.evaluate(fake)
        page.evaluate("document.querySelector('.ffx-pref').classList.add('open')" if page.locator('.ffx-pref').count() else '0')
        return page
    def fill(page, now, new, again=None):
        page.evaluate("v=>{ff360PasswordNow.value=v[0];ff360PasswordNew.value=v[1];ff360PasswordAgain.value=v[2]}", [now, new, new if again is None else again])
        page.locator('#ff360MyAccount button').first.evaluate('b=>b.click()')
        page.wait_for_timeout(120)
    empty = lambda page: page.evaluate("[ff360PasswordNow,ff360PasswordNew,ff360PasswordAgain].every(x=>x.value===''&&x.type==='password')")

    for role in ('manager', 'supervisor', 'customer_service', 'cashier', 'driver'):
        page = account(role)
        ck(role + ' has the section', page.evaluate("!ff360MyAccount.hidden&&!!ff360MyAccount.closest('.ffx-pref-scroll')"))
        page.close()

    page = account('cashier')
    for now, new, again, text in (('', 'newpass12345', None, 'الحالية'), ('old', 'short1', None, '10'), ('old', 'onlyletters', None, 'أرقام'), ('old', '1234567890', None, 'حروف'), ('samepass1234', 'samepass1234', None, 'نفسها'), ('old', 'newpass12345', 'newpass12346', 'متطابقتين'), ('old', 'كلمةطويلة1' * 5, None, 'طويلة')):
        fill(page, now, new, again)
        ck('refused before sending: ' + text, text in said(page) and page.evaluate('calls.length') == 0, (said(page), page.evaluate('JSON.stringify(calls)')[:300]))
    page.evaluate("fail.check={code:'invalid_credentials'}"); fill(page, 'wrong', 'newpass12345')
    ck('wrong current password changes nothing', 'الحالية غير صحيحة' in said(page) and not page.evaluate("calls.some(c=>c[0]==='update')"), said(page))
    page.evaluate("fail={};calls.length=0;other='someone'"); fill(page, 'old', 'newpass12345')
    ck('another person changes nothing', not page.evaluate("calls.some(c=>c[0]==='update')"))
    page.evaluate("other=null;calls.length=0;fail.update={code:'weak_password'}"); fill(page, 'old', 'newpass12345')
    ck('a weak password is explained', 'ضعيفة' in said(page), said(page))
    page.evaluate("calls.length=0;fail={out:{message:'x'}}"); fill(page, 'old', 'newpass12345')
    ck('half done is said as it is', said(page).startswith('تغيّرت كلمة المرور. تعذر'), said(page))
    page.evaluate("calls.length=0;fail={}"); fill(page, 'old', 'newpass12345')
    calls = page.evaluate('calls')
    ck('the order of steps', [c[0] for c in calls] == ['client', 'check', 'checkOut', 'update', 'out'], calls)
    ck('the check is not stored and closes itself', calls[0][1] is False and calls[2][1] == 'local', calls)
    ck('other devices leave, this one stays', calls[4][1] == 'others' and 'خرج حسابك' in said(page), said(page))
    ck('nothing stays in the fields', empty(page))
    page.evaluate("calls.length=0;slow=400"); fill(page, 'old', 'newpass12345')
    page.evaluate("window.dispatchEvent(new Event('ff-luxe-session-reset'));user={id:'other-account'};window.dispatchEvent(new Event('ff-assembly-snapshot-success'))"); page.wait_for_timeout(700)
    ck('the next account sees nothing of it', empty(page) and said(page) == '' and not page.evaluate("calls.some(c=>c[0]==='out')"), (said(page), page.evaluate('calls')))
    page.evaluate("slow=0;calls.length=0")
    page.once('dialog', lambda d: d.dismiss()); page.locator('#ff360MyAccount button').nth(1).evaluate('b=>b.click()'); page.wait_for_timeout(100)
    ck('other devices: asked first', page.evaluate('calls.length') == 0)
    page.once('dialog', lambda d: d.accept()); page.locator('#ff360MyAccount button').nth(1).evaluate('b=>b.click()'); page.wait_for_timeout(100)
    ck('other devices: then done', page.evaluate('calls') == [['out', 'others']] and 'خرج' in said(page))
    ck('no page error', not page.errors, page.errors)
    browser.close()
print('MY ACCOUNT PASS', passed)
