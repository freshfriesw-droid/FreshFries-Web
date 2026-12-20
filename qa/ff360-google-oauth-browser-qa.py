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
stopped=False
ready=False
preview_checkpoint=None
invalid_counts=False
prepare_error=None
with sync_playwright() as p:
 browser=p.chromium.launch(channel='chrome',headless=True)
 page=browser.new_page()
 def respond(route):
  global stopped,preview_checkpoint
  req=route.request; url=req.url
  if url=='https://freshfriesz.com/':
   return route.fulfill(status=200,content_type='text/html; charset=utf-8',body=fixture)
  if url=='https://freshfriesz.com/scripts/ff360-google-oauth.mjs?v=f1-prepare-denial-20261210':
   return route.fulfill(status=200,content_type='text/javascript',body=module)
  if url.startswith('https://freshfriesz.com/api/google/oauth/'):
   action=url.rsplit('/',1)[1]
   requests.append((action,req.method,req.headers.get('authorization'),req.post_data))
   if action=='health':
    return route.fulfill(json={'service':'ff360-oauth','configuredForActivation':server_open})
   if action=='readiness':
    assert req.method=='GET' and req.headers.get('authorization') is None
    return route.fulfill(status=200 if ready else 503,json={'ready':ready,'stage':'ready' if ready else 'vault_key_format'})
   if action=='status':
    return route.fulfill(json={'state':'stopped' if stopped else 'connected'})
   if action=='stop':
    assert req.method=='POST' and req.all_headers().get('origin')=='https://freshfriesz.com'
    assert req.headers.get('authorization')=='Bearer fixture.header.signature' and json.loads(req.post_data)=={}
    stopped=True
    return route.fulfill(json={'stopped':True})
   if action=='menu-copy-preview':
    payload=json.loads(req.post_data)
    assert req.headers.get('authorization')=='Bearer fixture.header.signature'
    assert payload['target']=='sam_mall'
    scan='12345678-1234-4234-8234-123456789abc'
    if payload['action']=='status':
     assert payload==dict(target='sam_mall',action='status')
     if preview_checkpoint is None:return route.fulfill(status=409,json={'error':'MENU_PREVIEW_STALE'})
     return route.fulfill(json=preview_checkpoint)
    rev=0 if payload['action']=='start' else payload['revision']+1
    if rev: assert payload==dict(target='sam_mall',action='advance',scanId=scan,revision=rev-1)
    result=dict(mode='preview_only',target='sam_mall',scanId=scan,revision=rev,phase='inventory' if rev==0 else 'photos',sourcePhotos=2,targetPhotos=0 if rev==0 else 2,checkedPhotos=min(rev,4))
    if rev==4: result.update(phase='complete',result='blocked_media',missingPhotos=1,ambiguousPhotos=0,matchedPhotos=1)
    preview_checkpoint=result
    return route.fulfill(json=result)
   if action=='menu-audit':
    assert req.all_headers().get('origin')=='https://freshfriesz.com'
    assert req.all_headers().get('authorization')=='Bearer fixture.header.signature'
    payload=json.loads(req.post_data)
    assert payload in ({},{'comparison':'d168'})
    result={'mode':'read_only','branches':[dict(branch=b,menus=1,sections=2,items=3,options=0,linkedItems=2,distinctMedia=2,sha256=str(i)*64) for i,b in enumerate(('cairo','sam_mall','khamseen'))]}
    if invalid_counts:result['branches'][1]['linkedItems']=4
    if payload:
     result['comparison']=[dict(branch='sam_mall',content='match',imageLinkCounts='different'),dict(branch='khamseen',content='not_comparable',imageLinkCounts='not_comparable')]
    return route.fulfill(json=result)
   if action=='prepare':
    # Exercise actual Chromium-generated Origin; do not synthesize this header.
    assert req.all_headers().get('origin')=='https://freshfriesz.com', 'browser Origin missing or invalid'
    assert req.all_headers().get('referer')=='https://freshfriesz.com/', 'referrer must contain origin only'
    assert req.method=='POST' and req.headers.get('authorization')=='Bearer fixture.header.signature'
    assert json.loads(req.post_data)=={'confirm':'prepare_google_oauth'}
    if prepare_error: return route.fulfill(status=403,json={'error':prepare_error,'detail':'not-for-display'})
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
 check=page.get_by_role('checkbox',name='أوافق على تهيئة مخزن OAuth لأول مرة دون فتح الاتصال الخارجي.')
 stop_check=page.get_by_role('checkbox',name='أؤكد إيقاف استخدام الربط داخل النظام دون إلغاء تفويض Google نفسه.')
 stop=page.get_by_role('button',name='إيقاف استخدام الربط')
 expect(inspect).to_be_enabled()
 expect(prepare).to_be_disabled()
 expect(connect).to_be_disabled()
 expect(audit).to_be_disabled()
 expect(compare).to_be_disabled()
 assert not requests
 inspect.click()
 expect(page.get_by_role('status')).to_contain_text('بوابة الاتصال الخارجي مغلقة')
 expect(prepare).to_be_disabled()
 expect(check).to_be_disabled()
 expect(page.get_by_role('status')).to_contain_text('إعداد مفتاح الخزنة غير صالح')
 ready=True
 inspect.click()
 expect(page.get_by_role('status')).to_contain_text('تهيئة الخادم سليمة')
 check.check()
 expect(prepare).to_be_enabled()
 prepare.click()
 expect(page.get_by_role('status')).to_contain_text('تمت تهيئة مخزن الربط')
 expect(check).not_to_be_checked()
 expect(connect).to_be_disabled()
 assert [x[0] for x in requests]==['health','readiness','health','readiness','health','readiness','prepare']
 assert requests[0][2] is None and requests[1][2] is None
 for prepare_error,expected in [('PREPARE_ORIGIN_DENIED','رفض الخادم مصدر طلب التهيئة'),('PREPARE_AUTH_CHECK_FAILED','تعذر التحقق من رمز الحساب'),('OWNER_MISMATCH','لا يطابق هوية المالك')]:
  inspect.click()
  expect(check).to_be_enabled()
  check.check()
  prepare.click()
  expect(page.get_by_role('status')).to_contain_text(expected)
  expect(page.get_by_role('status')).not_to_contain_text('not-for-display')
  expect(connect).to_be_disabled()
  expect(check).not_to_be_checked()
 prepare_error=None
 server_open=True
 inspect.click()
 expect(audit).to_be_enabled()
 audit.click()
 expect(page.get_by_role('status')).to_contain_text('تمت قراءة قوائم الفروع الثلاثة فعليًا')
 expect(page.get_by_text('سام مول — 1 قائمة، 2 قسم، 3 صنف',exact=False)).to_be_visible()
 assert [x[0] for x in requests][-3:]==['health','status','menu-audit']
 expect(compare).to_be_enabled()
 invalid_counts=True
 compare.click()
 expect(page.get_by_role('status')).to_contain_text('لا تفترض نجاح الربط')
 expect(page.get_by_text('سام مول — 1 قائمة',exact=False)).to_have_count(0)
 expect(compare).to_be_disabled()
 invalid_counts=False
 inspect.click()
 expect(compare).to_be_enabled()
 compare.click()
 expect(page.get_by_text('سام مول — المحتوى: مطابق؛ عدد روابط الصور: مختلف',exact=True)).to_be_visible()
 expect(page.get_by_text('شارع الخمسين — المحتوى: غير قابل للمقارنة؛ عدد روابط الصور: غير قابل للمقارنة',exact=True)).to_be_visible()
 expect(page.get_by_text('ولا تثبت تطابق الصور نفسها',exact=False)).to_be_visible()
 assert json.loads(requests[-1][3])=={'comparison':'d168'}
 start_preview=page.get_by_role('button',name='بدء جرد الصور — قراءة فقط')
 next_preview=page.get_by_role('button',name='متابعة جرد الصور')
 recover_preview=page.get_by_role('button',name='استعادة الجرد الحالي — قراءة فقط')
 expect(start_preview).to_be_enabled()
 expect(next_preview).to_be_disabled()
 expect(recover_preview).to_be_enabled()
 recover_preview.click()
 expect(page.get_by_role('status')).to_contain_text('لا يوجد جرد صالح')
 expect(start_preview).to_be_enabled()
 start_preview.click()
 expect(page.get_by_role('status')).to_contain_text('جرد جزئي')
 expect(next_preview).to_be_enabled()
 assert [x[0] for x in requests][-4:]==['menu-copy-preview']*4
 # Reinspect clears the local component checkpoint, simulating navigation/reload.
 inspect.click()
 expect(recover_preview).to_be_enabled()
 expect(next_preview).to_be_disabled()
 before=len(requests)
 recover_preview.click()
 expect(page.get_by_role('status')).to_contain_text('تمت استعادة الجرد الحالي')
 expect(next_preview).to_be_enabled()
 assert len(requests)==before+1 and json.loads(requests[-1][3])=={'target':'sam_mall','action':'status'}
 next_preview.click()
 expect(page.get_by_role('status')).to_contain_text('اكتمل جرد الصور للمعاينة فقط')
 expect(next_preview).to_be_disabled()
 expect(page.get_by_text('توجد صور تحتاج مراجعة؛ مفقودة: 1؛ ملتبسة: 0؛ مطابقة: 1',exact=True)).to_be_visible()
 before=len(requests)
 recover_preview.click()
 expect(page.get_by_role('status')).to_contain_text('اكتمل جرد الصور للمعاينة فقط')
 expect(next_preview).to_be_disabled()
 assert len(requests)==before+1 and json.loads(requests[-1][3])=={'target':'sam_mall','action':'status'}
 # A completed checkpoint with an impossible media verdict must not be displayed.
 preview_checkpoint=dict(preview_checkpoint,result='unchanged')
 recover_preview.click()
 expect(page.get_by_role('status')).to_contain_text('لا تفترض نجاح الربط')
 expect(page.get_by_text('لا فروق وفق الجرد',exact=False)).to_have_count(0)
 expect(page.get_by_text('توجد صور تحتاج مراجعة؛ مفقودة: 1',exact=False)).to_have_count(0)
 expect(next_preview).to_be_disabled()
 inspect.click()
 expect(recover_preview).to_be_enabled()
 expect(stop).to_be_disabled()
 stop_check.check()
 expect(stop).to_be_enabled()
 stop.click()
 expect(page.get_by_role('status')).to_contain_text('تم إيقاف استخدام الربط داخل النظام')
 assert [x[0] for x in requests][-2:]==['stop','status']
 expect(audit).to_be_disabled()
 expect(compare).to_be_disabled()
 expect(stop).to_be_disabled()
 expect(recover_preview).to_be_disabled()
 page.evaluate('window.fixtureScope()')
 expect(page.get_by_text('سام مول — المحتوى: مطابق؛ عدد روابط الصور: مختلف',exact=True)).to_have_count(0)
 expect(inspect).to_be_disabled()
 expect(prepare).to_be_disabled()
 expect(connect).to_be_disabled()
 expect(audit).to_be_disabled()
 expect(compare).to_be_disabled()
 expect(stop).to_be_disabled()
 browser.close()
print('PASS: actual integration component, explicit confirmation, no live request and scope denial')
