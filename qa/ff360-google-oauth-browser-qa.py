from pathlib import Path
import json
from playwright.sync_api import sync_playwright, expect
root=Path(__file__).resolve().parents[1]
html=(root/'index.html').read_text()
start=html.index('function appendGoogleOAuth(body){')
end=html.index('function appendOfferReference(body){',start)
module=(root/'scripts/ff360-google-oauth.mjs').read_text()
assert html.count("appendGoogleOAuth(body);appendOfferReference(body);")==1
assert "[data-ff360-google-oauth]')?.ff360OAuthReset?.()" in html
# Test the exact production component and module, with all requests intercepted.
fixture="""<!doctype html><html dir="rtl"><head><meta charset="utf-8"></head><body><main id="home"></main><script>
let actor='owner-fixture',navEpoch='fixture-epoch',view='module',currentModule='integration',valid=true,globalScope=true;
const home=document.getElementById('home');
const client={auth:{getSession:async()=>({data:{session:{user:{id:actor},access_token:'fixture.header.signature'}},error:null})}};
const identity=()=>valid?actor:null;
const centerRead=()=>({branch_id:globalScope?null:'b1'});
const $x=()=>({value:globalScope?'':'b1'});
const create=(tag,cls,txt)=>{const e=document.createElement(tag);if(cls)e.className=cls;if(txt!==undefined)e.textContent=txt;return e};
const btn=(txt,fn)=>{const b=create('button','',txt);b.type='button';b.onclick=fn;return b};
"""+html[start:end]+"""
appendGoogleOAuth(home);
window.fixtureScope=()=>{globalScope=false;home.querySelector('[data-ff360-google-oauth]').ff360OAuthReset();};
</script></body></html>"""
requests=[]
server_open=False
with sync_playwright() as p:
 browser=p.chromium.launch(channel='chrome',headless=True)
 page=browser.new_page()
 def respond(route):
  req=route.request; url=req.url
  if url=='https://freshfriesz.com/':
   return route.fulfill(status=200,content_type='text/html; charset=utf-8',body=fixture)
  if url=='https://freshfriesz.com/scripts/ff360-google-oauth.mjs?v=507b7c5a':
   return route.fulfill(status=200,content_type='text/javascript',body=module)
  if url.startswith('https://freshfriesz.com/api/google/oauth/'):
   action=url.rsplit('/',1)[1]
   requests.append((action,req.method,req.headers.get('authorization'),req.post_data))
   if action=='health':
    return route.fulfill(json={'service':'ff360-oauth','configuredForActivation':server_open})
   if action=='status':
    return route.fulfill(json={'state':'connected'})
   if action=='menu-audit':
    assert req.all_headers().get('origin')=='https://freshfriesz.com'
    assert req.all_headers().get('authorization')=='Bearer fixture.header.signature'
    payload=json.loads(req.post_data)
    assert payload in ({},{'comparison':'d168'})
    result={'mode':'read_only','branches':[dict(branch=b,menus=1,sections=2,items=3,options=0,linkedItems=2,distinctMedia=2,sha256='a'*64) for b in ('cairo','sam_mall','khamseen')]}
    if payload:
     result['comparison']=[dict(branch='sam_mall',content='match',imageLinkCounts='different'),dict(branch='khamseen',content='not_comparable',imageLinkCounts='not_comparable')]
    return route.fulfill(json=result)
   if action=='prepare':
    # Exercise actual Chromium-generated Origin; do not synthesize this header.
    assert req.all_headers().get('origin')=='https://freshfriesz.com', 'browser Origin missing or invalid'
    assert req.all_headers().get('referer')=='https://freshfriesz.com/', 'referrer must contain origin only'
    assert req.method=='POST' and req.headers.get('authorization')=='Bearer fixture.header.signature'
    assert json.loads(req.post_data)=={'confirm':'prepare_google_oauth'}
    return route.fulfill(json={'prepared':True})
  return route.abort()
 page.on('pageerror',lambda error:print('FIXTURE SCRIPT ERROR:',str(error)[:200]))
 page.route('**/*',respond)
 page.goto('https://freshfriesz.com/')
 inspect=page.get_by_role('button',name='فحص حالة خادم الربط')
 prepare=page.get_by_role('button',name='تهيئة مخزن الربط')
 connect=page.get_by_role('button',name='ربط حساب Google')
 audit=page.get_by_role('button',name='فحص قوائم الفروع الثلاثة — قراءة فقط')
 compare=page.get_by_role('button',name='مقارنة المنيو وفق القرار 168 — قراءة فقط')
 check=page.get_by_role('checkbox')
 expect(inspect).to_be_enabled()
 expect(prepare).to_be_disabled()
 expect(connect).to_be_disabled()
 expect(audit).to_be_disabled()
 expect(compare).to_be_disabled()
 assert not requests
 inspect.click()
 expect(page.get_by_role('status')).to_contain_text('بوابة الاتصال الخارجي مغلقة')
 expect(prepare).to_be_disabled()
 check.check()
 expect(prepare).to_be_enabled()
 prepare.click()
 expect(page.get_by_role('status')).to_contain_text('تمت تهيئة مخزن الربط')
 expect(check).not_to_be_checked()
 expect(connect).to_be_disabled()
 assert [x[0] for x in requests]==['health','health','prepare']
 assert requests[0][2] is None and requests[1][2] is None
 server_open=True
 inspect.click()
 expect(audit).to_be_enabled()
 audit.click()
 expect(page.get_by_role('status')).to_contain_text('تمت قراءة قوائم الفروع الثلاثة فعليًا')
 expect(page.get_by_text('سام مول — 1 قائمة، 2 قسم، 3 صنف',exact=False)).to_be_visible()
 assert [x[0] for x in requests][-3:]==['health','status','menu-audit']
 expect(compare).to_be_enabled()
 compare.click()
 expect(page.get_by_text('سام مول — المحتوى: مطابق؛ عدد روابط الصور: مختلف',exact=True)).to_be_visible()
 expect(page.get_by_text('شارع الخمسين — المحتوى: غير قابل للمقارنة؛ عدد روابط الصور: غير قابل للمقارنة',exact=True)).to_be_visible()
 expect(page.get_by_text('ولا تثبت تطابق الصور نفسها',exact=False)).to_be_visible()
 assert json.loads(requests[-1][3])=={'comparison':'d168'}
 page.evaluate('window.fixtureScope()')
 expect(page.get_by_text('سام مول — المحتوى: مطابق؛ عدد روابط الصور: مختلف',exact=True)).to_have_count(0)
 expect(inspect).to_be_disabled()
 expect(prepare).to_be_disabled()
 expect(connect).to_be_disabled()
 expect(audit).to_be_disabled()
 expect(compare).to_be_disabled()
 browser.close()
print('PASS: actual integration component, explicit confirmation, no live request and scope denial')
