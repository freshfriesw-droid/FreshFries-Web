"""A02: real application parser/cart callbacks and decision-71 official picker.
All identities, prices and cross-origin responses are test fixtures. No live writes.
CI exercises browser-native cross-origin messages; FF_QA_INLINE supports isolated
local browsers without loopback/network access and labels the simulated origin.
"""
import base64
import copy
import datetime
import json
import os
import re
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from playwright.sync_api import sync_playwright, TimeoutError as PlaywrightTimeoutError
import runpy
runpy.run_path(str(Path(__file__).resolve().parent/'ff360-unified-preview-qa.py'),run_name='__main__')

root = Path(os.environ.get('FF_QA_ROOT', Path(__file__).resolve().parents[1]))
inline = os.environ.get('FF_QA_INLINE') == '1'
source = Path(os.environ.get('FF_QA_INDEX', root/'index.html'))
out = root/'a02-evidence'; out.mkdir(exist_ok=True)
server = ThreadingHTTPServer(('127.0.0.1', 0), partial(SimpleHTTPRequestHandler, directory=root))
Thread(target=server.serve_forever, daemon=True).start()
origin = f'http://127.0.0.1:{server.server_port}/'
menu_url = 'https://menu.freshfriesz.com/?ff360=items'
api_url = 'https://bnlwciukxfpsmdbjhclr.supabase.co/rest/v1/rpc/ff_public_menu_live'
rows = [
    dict(id='chicken', name='تشكن فرايز', price=1500, active=True, parser_aliases=['تشكن'], ff360_sku='FF-MN-002', ff360_options=['m2']),
    dict(id='burger', name='سماش برجر دبل أسمر', price=2000, active=True, parser_aliases=['برجر اسمر دبل'], ff360_sku='FF-BG-004', ff360_options=['b4']),
    dict(id='fries-addon', name='إكسترا فرايز', price=500, active=True, parser_aliases=[], ff360_sku='FF-ADD-002', ff360_options=['a2']),
    dict(id='white-bread', name='قطعتين خبز أبيض', price=150, active=True, parser_aliases=[], ff360_sku='FF-ADD-008', ff360_options=['a13']),
    dict(id='brown-bread', name='قطعتين خبز أسمر', price=200, active=True, parser_aliases=[], ff360_sku='FF-ADD-009', ff360_options=['a14']),
]
# Minimal controlled fixture with V14 shape; unused options are not real catalog data.
options = {f'x{i}': dict(sku=f'FIXTURE-{i}', price=1, available=False, requiresMeal=False, name=f'fixture {i}', linkAddonIds=[]) for i in range(25)}
options.update(m2=dict(sku='FF-MN-002', price=1500, available=True, requiresMeal=False, name='تشكن فرايز', linkAddonIds=[]), b4=dict(sku='FF-BG-004', price=2000, available=True, requiresMeal=False, name='سماش برجر دبل أسمر', linkAddonIds=[]), a2=dict(sku='FF-ADD-002', price=500, available=True, requiresMeal=True, name='إكسترا فرايز', linkAddonIds=['extra_fries']))
options.update(a13=dict(sku='FF-ADD-008', price=150, available=True, requiresMeal=False, name='قطعتين خبز أبيض', linkAddonIds=[]), a14=dict(sku='FF-ADD-009', price=200, available=True, requiresMeal=False, name='قطعتين خبز أسمر', linkAddonIds=[]))
catalog = dict(version='V14', options=options, rules={'m2':[{'addonId':a,'maxPerUnit':1} for a in ('extra_fries','white_bread','brown_bread')]}, addonSkus={'extra_fries':'FF-ADD-002','white_bread':'FF-ADD-008','brown_bread':'FF-ADD-009'}, onionOptions=['بصل عادي','بصل مكرمل'], offers=[], allergyStatus='hidden')
message = dict(type='ff360:selection', version='V14', lines=[dict(id='m2~1', option_id='m2', sku='FF-MN-002', quantity=1, unit_price=1500, onion=None, addons=[dict(id='extra_fries', sku='FF-ADD-002', quantity=1, unit_price=500),dict(id='white_bread',sku='FF-ADD-008',quantity=1,unit_price=150),dict(id='brown_bread',sku='FF-ADD-009',quantity=1,unit_price=200)])], total=2350)
fixture = """rows=>{
 document.body.dataset.access='staff'; document.body.classList.remove('ff-booting');
 document.getElementById('loginOverlay').classList.add('hidden'); user={id:'a02-fixture'};
 const branches=[{id:'fixture-cairo',name:'القاهرة',code:'cairo'}];
 data={role:'customer_service',branches,orders:[],drivers:[],offers:[]};
 selfPermissions={create_order:true,edit_order:true};
 window.__qaWrites=[];
 rpc=async(name,args)=>{if(name==='ff49_catalog')return structuredClone(rows);if(name==='ff_luxe_dispatch_preview')return {state:'waiting'};if(/submit|create.*order|create.*addition|burger_send/.test(name)){__qaWrites.push(name);throw Error('QA writes forbidden');}return [];};
 ff49Catalog=rows;ff49CatalogActor=user.id;ff49CatalogAt=Date.now();draw();
 document.getElementById('staffView').classList.remove('hidden'); document.getElementById('serviceOnly').classList.remove('hidden');
 document.getElementById('ffx-hero-new').click();document.getElementById('newBranch').value='fixture-cairo';
 window.dispatchEvent(new Event('ff-assembly-snapshot-success'));
}"""

def child_html(simulated=False):
    # Fixed origin handshake for CI; offline mode uses explicit synthetic MessageEvent.
    send = "m=>parent.dispatchEvent(new MessageEvent('message',{origin:'https://menu.freshfriesz.com',source:window,data:m}))" if simulated else 'm=>parent.postMessage(m,'+json.dumps(origin.rstrip('/'))+')'
    child = '''<!doctype html><meta charset="utf-8"><button id="choose" disabled>اعتماد اختيار الاختبار</button><p id="result"></p><script>
 const send=SEND, selection=SELECTION; let context=null;
 window.addEventListener('message',e=>{if(e.source!==parent||e.origin!==PARENT)return;
 if(e.data?.type==='ff360:context'){context=e.data;document.querySelector('#choose').disabled=false;}
 if(e.data?.type==='ff360:result'&&e.data.nonce===context?.nonce)document.querySelector('#result').textContent=String(e.data.ok);});
 document.querySelector('#choose').onclick=()=>{const result=document.querySelector('#result');result.textContent='';result.dataset.requests=String(Number(result.dataset.requests||0)+1);send({...selection,nonce:context.nonce,branch:context.branch});};
 send({type:'ff360:ready',version:'V14'});
 </script>'''.replace('SEND',send).replace('SELECTION',json.dumps(message,ensure_ascii=False)).replace('PARENT',json.dumps('https://freshfriesz.com' if simulated else origin.rstrip('/')))
    if simulated:
        child=child.replace('<script>',"<script>window.postMessage=(m,o)=>window.dispatchEvent(new MessageEvent('message',{origin:'https://freshfriesz.com',source:parent,data:m}));",1)
    return child

def inline_host():
    h=source.read_text();deferred=[]
    def script(m):
        src=m.group(1)
        if src.startswith('http'): return '<!-- external SDK omitted in fixture -->'
        b=(root/src.split('?')[0]).read_text();assert not re.search(r'</script',b,re.I)
        deferred.append('<script>\n'+b+'\n</script>');return '<!-- deferred -->'
    h=re.sub(r'<script[^>]*\bsrc="([^"]+)"[^>]*>\s*</script>',script,h,flags=re.I)
    def link(m):
        if 'rel="stylesheet"' in m.group(0):return '<style>'+(root/m.group(1).split('?')[0]).read_text()+'</style>'
        return '<!-- fixture link -->'
    h=re.sub(r'<link[^>]*\bhref="([^"]+)"[^>]*>',link,h,flags=re.I)
    h=h.replace('</body>','\n'.join(deferred)+'\n</body>')
    h=h.replace('./assets/ff-official-logo.png','data:image/png;base64,'+base64.b64encode((root/'assets/ff-official-logo.png').read_bytes()).decode())
    stub='''<script>(()=>{for(const k of ['localStorage','sessionStorage']){const m=new Map();Object.defineProperty(window,k,{configurable:true,value:{getItem:x=>m.has(String(x))?m.get(String(x)):null,setItem:(x,v)=>m.set(String(x),String(v)),removeItem:x=>m.delete(String(x)),clear:()=>m.clear(),key:i=>[...m.keys()][i]??null,get length(){return m.size}}});}window.__remote=CATALOG;window.fetch=async()=>{const c=structuredClone(__remote);c.serverNow=new Date().toISOString();return {ok:true,status:200,json:async()=>c}};window.__child=CHILD;const d=Object.getOwnPropertyDescriptor(HTMLIFrameElement.prototype,'src');Object.defineProperty(HTMLIFrameElement.prototype,'src',{configurable:true,get:d.get,set(v){if(String(v)===MENU&&this.closest('#ff360PickerDialog'))this.srcdoc=__child;else d.set.call(this,v)}});})();</script>'''
    for a,b in [('CATALOG',json.dumps(catalog,ensure_ascii=False)),('CHILD',json.dumps(child_html(True),ensure_ascii=False).replace('</','<\\/')),('MENU',json.dumps(menu_url))]:stub=stub.replace(a,b)
    return h.replace('<head>','<head>'+stub,1)

with sync_playwright() as pw:
    browser=pw.chromium.launch(executable_path='/usr/bin/chromium',headless=True,args=['--no-sandbox']) if inline else pw.chromium.launch(channel='chrome')
    for width in (390,1280):
        remote=copy.deepcopy(catalog)
        ctx=browser.new_context(viewport={'width':width,'height':900},is_mobile=width<850,service_workers='block')
        def route(r):
            if inline:return r.abort()
            if r.request.url.startswith(origin):return r.continue_()
            if r.request.url==menu_url:return r.fulfill(status=200,content_type='text/html; charset=utf-8',body=child_html())
            if r.request.url==api_url:
                headers={'Access-Control-Allow-Origin':'*','Access-Control-Allow-Methods':'POST, OPTIONS','Access-Control-Allow-Headers':'apikey,content-type'}
                if r.request.method=='OPTIONS':return r.fulfill(status=204,headers=headers)
                body=copy.deepcopy(remote);body['serverNow']=datetime.datetime.now(datetime.timezone.utc).isoformat()
                return r.fulfill(status=200,headers=headers,content_type='application/json',body=json.dumps(body,ensure_ascii=False))
            return r.abort()
        ctx.route('**/*',route);page=ctx.new_page();errors=[];page.on('pageerror',lambda e:errors.append(str(e)))
        page.set_default_timeout(12000)
        if inline: page.set_content(inline_host(),wait_until='load',timeout=30000)
        else: page.goto(origin)
        page.wait_for_function("typeof window.ffLuxeOrderText?.appendText==='function' && typeof window.ff360OfficialMenu?.convert==='function'")
        page.evaluate(fixture,rows)
        page.locator('#ffbTabMenu').evaluate('''b=>{const parents=[];for(let n=b;n;n=n.parentElement)parents.push(n);for(const n of parents.reverse()){if(n.matches('details'))n.open=true;if(n.matches('.ff-menu-closed,.ffl-collapsed'))n.querySelector(':scope > .ff-menu-toggle[aria-expanded=false],:scope > .ffl-fold-toggle[aria-expanded=false]')?.click();}b.click()}''')
        # The form opens on the customer step; the picker is on the second.
        page.evaluate('''()=>{document.querySelector('#ffx-nav [data-key="new"]')?.click();document.querySelector('[data-ff-order-step="2"]').click();}''')
        page.locator('#ff360MainPicker').wait_for(state='visible')
        assert page.locator('#ffbMenuGrid').is_hidden(), 'legacy picker must not be accessible'
        draft=page.locator('#newItems')
        raw='١ تشكن بدون شطّة | 1200\n2 برجر اسمر دبل\nملاحظة: اتصل بالعميل'
        draft.evaluate('(el,raw)=>{el.value=raw;el.dispatchEvent(new Event("input",{bubbles:true}))}',raw)
        plus=page.locator('#ffbCart').get_by_role('button',name='زيادة تشكن فرايز',exact=True)
        minus=page.locator('#ffbCart').get_by_role('button',name='تقليل تشكن فرايز',exact=True)
        plus.click(); assert draft.input_value()=='2 تشكن بدون شطّة | 1200\n2 برجر اسمر دبل\nملاحظة: اتصل بالعميل'
        page.locator('#ffbUndoCart').evaluate('(b)=>b.click()');assert draft.input_value()==raw
        plus.click();minus.evaluate('(b)=>b.click()');minus.evaluate('(b)=>b.click()');assert draft.input_value()=='2 برجر اسمر دبل\nملاحظة: اتصل بالعميل'
        page.locator('#ffbUndoCart').evaluate('(b)=>b.click()');assert 'بدون شطّة | 1200' in draft.input_value()
        draft.evaluate('(el)=>{el.value+="\\nملاحظة: جديدة";el.dispatchEvent(new Event("input",{bubbles:true}))}');assert page.locator('#ffbUndoCart').count()==0
        page.locator('#ffbCart').screenshot(path=out/f'cart-{width}.png')
        # Catalog tile removal must not silently discard a different priced or noted line.
        separate='١ تشكن\n١ تشكن بدون شطّة | 1200\n1 تشكن | 1300\nملاحظة: اتصل بالعميل'
        draft.evaluate('(el,raw)=>{el.value=raw;el.dispatchEvent(new Event("input",{bubbles:true}))}',separate)
        remove="el=>window.ffLuxeOrderText.appendText(el,{name:'تشكن فرايز',price:1500},-1)"
        draft.evaluate(remove)
        assert draft.input_value()==separate.split('\n',1)[1]
        assert draft.evaluate("el=>{try{("+remove+")(el);return false}catch(e){return e.message.includes('السطر')}}")
        assert draft.input_value()==separate.split('\n',1)[1]
        page.locator('#ffbUndoCart').evaluate('(b)=>b.click()')
        assert draft.input_value()==separate
        # Real current launcher, real host protocol, no mutation RPC. Retain non-item notes.
        draft.evaluate('(el)=>{el.value="ملاحظة: اختبار";el.dispatchEvent(new Event("input",{bubbles:true}))}')
        page.locator('#ff360MainPicker').click(); dialog=page.locator('#ff360PickerDialog');dialog.wait_for(state='visible')
        pick=page.frame_locator('#ff360PickerDialog iframe').locator('#choose');pick.wait_for();page.wait_for_function("document.getElementById('ff360PickerDialog').open")
        # Native launcher above; the cross-origin child is a synthetic fixture.
        # Wait for both ends of the handshake before invoking its real handler.
        page.wait_for_function("!document.getElementById('ff360PickerConfirm').disabled")
        requests=pick.evaluate("b=>{if(b.disabled)throw Error('fixture context missing');b.click();return b.ownerDocument.querySelector('#result').dataset.requests}")
        assert requests=='1', 'fixture must emit exactly one selection'
        try:
            page.wait_for_function("document.getElementById('newItems').value.includes('إكسترا فرايز')")
        except PlaywrightTimeoutError:
            print(json.dumps(dict(width=width,stage='initial-transfer',host_status=dialog.locator('[role=status]').text_content(timeout=1000),requests=requests,page_errors=errors),ensure_ascii=False),flush=True)
            raise
        parsed=page.evaluate("ff49ParseItemsAndNotes(document.querySelector('#newItems').value)");assert not parsed['errors']
        assert len(parsed['items'])==4 and sum(i['qty']*i['price'] for i in parsed['items'])==2350
        for name in ('قطعتين خبز أبيض','قطعتين خبز أسمر'):
            assert any(i['name']==name and 'إضافة مرتبطة' in i['item_notes'] for i in parsed['items']),parsed
        assert 'وجبة مرتبطة' in parsed['items'][0]['item_notes'] and 'إضافة مرتبطة' in parsed['items'][1]['item_notes']
        assert 'ملاحظة: اختبار' in draft.input_value();dialog.wait_for(state='hidden')
        assert page.evaluate('__qaWrites.length')==0
        # Reject changed price and preserve draft. Re-open exact same route.
        before=draft.input_value();remote['options']['m2']['price']=1600
        if inline:page.evaluate("__remote.options.m2.price=1600")
        page.locator('#ff360MainPicker').click();dialog.wait_for(state='visible');frame=page.frame_locator('#ff360PickerDialog iframe');frame.locator('#choose').wait_for()
        # A delayed close event from the previous modal must not destroy the reopened picker.
        dialog.evaluate("d=>d.dispatchEvent(new Event('close'))")
        assert dialog.locator('iframe').count()==1
        # The fixture-only button sends a native cross-origin postMessage. Wait for
        # both sides of the handshake, then invoke its actual click handler without
        # coordinate hit-testing (the application launcher above stays native).
        page.wait_for_function("!document.getElementById('ff360PickerConfirm').disabled")
        frame.locator('#choose').evaluate("b=>{if(b.disabled)throw Error('fixture context missing');b.click()}")
        assert frame.locator('#result').get_attribute('data-requests')=='1', 'fixture must emit exactly one selection'
        try:
            frame.locator('#result').filter(has_text='false').wait_for()
        except PlaywrightTimeoutError:
            # Keep the native result assertion; collect bounded fixture-only diagnostics.
            print(json.dumps(dict(width=width, stage='stale-price', host_status=dialog.locator('[role=status]').text_content(timeout=1000), frame_result=frame.locator('#result').text_content(timeout=1000), requests=frame.locator('#result').get_attribute('data-requests',timeout=1000), draft_unchanged=draft.input_value()==before, page_errors=errors),ensure_ascii=False),flush=True)
            raise
        assert frame.locator('#result').text_content()=='false'
        assert draft.input_value()==before and page.evaluate('__qaWrites.length')==0
        # Independent context-drift regression: exact iframe/nonce but a changed draft.
        remote['options']['m2']['price']=1500
        if inline:page.evaluate("__remote.options.m2.price=1500")
        changed=before+'\nملاحظة: تغيرت المسودة أثناء فتح المنيو'
        draft.evaluate('(el,value)=>{el.value=value;el.dispatchEvent(new Event("input",{bubbles:true}))}',changed)
        frame.locator('#choose').evaluate("b=>{if(b.disabled)throw Error('fixture context missing');b.click()}")
        assert frame.locator('#result').get_attribute('data-requests')=='2', 'fixture must emit a second selection'
        frame.locator('#result').filter(has_text='false').wait_for()
        assert frame.locator('#result').text_content()=='false'
        assert 'تغير الفرع أو الجلسة أو المسودة' in dialog.locator('[role=status]').text_content()
        assert frame.locator('#result').get_attribute('data-requests')=='2'
        assert draft.input_value()==changed and page.evaluate('__qaWrites.length')==0
        dialog.get_by_role('button',name='إغلاق',exact=True).click();assert not errors,errors
        # Actual reservation and late-addition event handlers; all RPC responses are synthetic.
        outcome=page.evaluate("""async()=>{
         const original={rpc,toast,reload,ff49RefreshReservations,confirm:window.confirm,prompt:window.prompt};
         const host=document.createElement('div');document.body.append(host);
         const messages=[],requests=[];let next=null,pending=null,refreshes=0;
         const settle=()=>new Promise(resolve=>setTimeout(resolve,0));
         // The page's own background reads keep their fixture and are not counted.
         rpc=async(name,args)=>{if(!['ff49_reservation_transition','ff52_late_driver_decide'].includes(name))return original.rpc(name,args);requests.push({name,args});if(pending)return await pending;return structuredClone(next)};
         toast=s=>messages.push(String(s));reload=async()=>{refreshes++};ff49RefreshReservations=async()=>{refreshes++};
         window.confirm=()=>true;window.prompt=()=> 'QA reason';
         const make=(key,value)=>{const b=document.createElement('button');b.dataset[key]=value;host.append(b);return b};
         const id='00000000-0000-4000-8000-000000000001';
         try{
          const card=document.createElement('div');card.dataset.ff49ReserveId=id;host.append(card);
          const a=make('ff49ReserveNext','reviewed');card.append(a);
          next={reservation_id:id,status:'reviewed'};a.click();await settle();
          if(!messages.some(s=>s==='تم تحديث الحجز')||refreshes!==1)throw Error('valid reservation ack not confirmed');
          messages.length=0;next={reservation_id:id,status:'confirmed'};a.click();await settle();
          if(messages.some(s=>s==='تم تحديث الحجز')||!messages.some(s=>s.includes('لم يؤكد الخادم'))||refreshes!==1)throw Error('contradictory reservation acknowledged');
          messages.length=0;const l=make('ff52Accept',id);next={accepted:false};l.click();await settle();
          if(!messages.some(s=>s.includes('لم يؤكد الخادم'))||messages.some(s=>s.includes('تم قبول الإضافة')))throw Error('false acceptance acknowledged');
          messages.length=0;const rej=make('ff52Reject',id);next={accepted:false};rej.click();await settle();
          if(!messages.some(s=>s==='تم رفض الإضافة وإلغاؤها')||refreshes!==2)throw Error('confirmed rejection missing');
          messages.length=0;let resolve;pending=new Promise(r=>{resolve=r});const n=requests.length;l.click();rej.click();await settle();
          if(requests.length!==n+1)throw Error('duplicate local mutation');
          ff28Epoch++;resolve({accepted:true});await settle();pending=null;
          if(messages.length||refreshes!==2)throw Error('stale session acknowledgement exposed');
          return {requests:requests.length,refreshes,stale:true};
         }finally{host.remove();rpc=original.rpc;toast=original.toast;reload=original.reload;ff49RefreshReservations=original.ff49RefreshReservations;window.confirm=original.confirm;window.prompt=original.prompt;}
        }""")
        assert outcome=={'requests':5,'refreshes':2,'stale':True},outcome
        # Confirm handover, optional rating, break and route save against actual UI handlers.
        followup=page.evaluate("""async()=>{
         const original={rpc,toast,reload,star:window.ffLuxeStarPrompt,role:data.role,branches:data.branches,drivers:data.drivers,presence:data.my_presence};
         const host=document.createElement('div');document.body.append(host);
         const messages=[],requests=[];let reply={},pending=null,prompted=0,refreshes=0;
         const settle=()=>new Promise(r=>setTimeout(r,0));
         toast=s=>messages.push(String(s));reload=async()=>{refreshes++};
         const id='00000000-0000-4000-8000-000000000002',driver='00000000-0000-4000-8000-000000000003',branch='00000000-0000-4000-8000-000000000004';
         const routeRow={id,branch_id:branch,driver_id:driver,driver_name:'fixture',active:true,area_terms:['fixture'],start_local:'09:00:00',end_local:'10:00:00'};
         rpc=async(name,args)=>{requests.push({name,args});if(pending)return pending;if(name==='ff52_admin_route_list')return structuredClone(reply.rows??[]);return structuredClone(reply[name]??{});};
         window.ffLuxeStarPrompt=async()=>{prompted++;return {stars:4,note:'fixture'}};
         const hand=()=>{const b=document.createElement('button');b.dataset.cashier=id;b.dataset.stage='handed_over';host.append(b);return b};
         try{
          data.role='cashier';const a=hand(),b=hand();
          reply={ff38_cashier_set_stage:{stage:'ready',order_id:id}};a.click();await settle();
          if(prompted||messages.some(s=>s==='تم تسليم الطلب للموصل'))throw Error('contradictory handover acknowledged');
          messages.length=0;reply={ff38_cashier_set_stage:{stage:'handed_over',order_id:id},ff_luxe_rate_driver_cashier:{saved:true,role:'manager'}};a.click();await settle();
          if(prompted!==1||messages.some(s=>s==='تم حفظ تقييم الموصل')||!messages.some(s=>s==='تم تسليم الطلب للموصل'))throw Error('rating role not checked');
          messages.length=0;reply.ff_luxe_rate_driver_cashier={saved:true,role:'cashier'};a.click();await settle();
          if(!messages.some(s=>s==='تم حفظ تقييم الموصل'))throw Error('valid rating rejected');
          messages.length=0;let resolve;pending=new Promise(r=>resolve=r);const n=requests.length;a.click();b.click();await settle();if(requests.length!==n+1)throw Error('duplicate handover');
          ff28Epoch++;resolve({stage:'handed_over',order_id:id});await settle();pending=null;if(messages.length||prompted!==2)throw Error('stale handover exposed');
          data.role='driver';data.my_presence='ready';const br=$('ff51BreakBtn');br.disabled=false;
          reply={ff51_driver_set_break:{state:'ready'}};br.click();await settle();if(messages.some(s=>s.includes('بدأت الاستراحة')||s.includes('انتهت الاستراحة')))throw Error('wrong break ack');
          messages.length=0;reply.ff51_driver_set_break={state:'paused'};br.click();await settle();if(!messages.some(s=>s.includes('بدأت الاستراحة')))throw Error('valid break rejected');
          data.role='manager';data.branches=[{id:branch,name:'fixture'}];data.drivers=[{id:driver,branch_id:branch,name:'fixture'}];
          $('ff52RoutesPanel').classList.remove('hidden');ff52RouteSelections();$('ff52RouteAreas').value='fixture';$('ff52RouteStart').value='09:00';$('ff52RouteEnd').value='10:00';$('ff52RouteActive').value='true';
          const save=$('ff52RouteSave');save.disabled=false;messages.length=0;
          reply={ff52_admin_route_save:{id,saved:true},rows:[{...routeRow,active:false}]};save.click();await settle();
          if(messages.some(s=>s==='تم تحديث قواعد التوجيه'))throw Error('wrong route readback accepted');
          messages.length=0;reply.rows=[routeRow];save.click();await settle();if(!messages.some(s=>s==='تم تحديث قواعد التوجيه'))throw Error('valid route readback rejected');
          messages.length=0;let routeResolve;pending=new Promise(r=>routeResolve=r);const q=ff52LoadRoutes();ff28Epoch++;routeResolve([routeRow]);await q;pending=null;
          if(messages.length)throw Error('stale route read exposed');
          return {handover:true,breakState:true,routeReadback:true};
         }finally{host.remove();$('ff52RoutesPanel').classList.add('hidden');rpc=original.rpc;toast=original.toast;reload=original.reload;window.ffLuxeStarPrompt=original.star;data.role=original.role;data.branches=original.branches;data.drivers=original.drivers;data.my_presence=original.presence;}
        }""")
        assert followup=={'handover':True,'breakState':True,'routeReadback':True},followup
        # Owner decision 2026-12-24: «مع» between two menu items waits for the employee's confirmation in every order input.
        split=page.evaluate("""async()=>{
         const $=x=>document.getElementById(x),settle=()=>new Promise(r=>setTimeout(r,150)),out={},keep={rpc,toast,orders:data.orders,catalog:ff49Catalog,perms:selfPermissions,draft:$('newItems').value,phone:$('newPhone').value,area:$('newArea').value};
         const menu=[{id:'b',name:'سماش برجر أبيض',price:1200,category:'البرجر',active:true},{id:'f',name:'فرايز',price:1000,category:'الوجبات الرئيسية',active:true},{id:'k',name:'علبة كاتشب',price:100,category:'الإضافات',active:true}],messages=[],calls=[];
         rpc=async name=>{calls.push(name);return name==='ff49_catalog'?structuredClone(menu):name==='ff_luxe_dispatch_preview'?{state:'waiting'}:[]};toast=x=>messages.push(String(x));ff49Catalog=menu;ff49CatalogAt=Date.now();
         const type=(id,v)=>{$(id).value=v;$(id).dispatchEvent(new Event('input',{bubbles:true}))},text='1 برجر ابيض مع بطاط',lines='1 برجر ابيض\\n1 بطاط';
         try{
          type('ffbQuickInput',text+'\\nملاحظة: اتصل');$('ffbApplyText').click();await settle();
          const quick=$('ffbQuickReview'),b=quick.querySelector('[data-ff49-split]');
          out.quickBlocked=!$('ffbQuickCommit')&&quick.textContent.includes('1 × سماش برجر أبيض (1200 ريال) + 1 × فرايز (1000 ريال)');
          b.click();await settle();out.quick=$('ffbQuickInput').value===lines+'\\nملاحظة: اتصل'&&!!$('ffbQuickCommit')&&quick.querySelectorAll('.ff75-review-error').length===0;
          type('newItems','1 برجر ابيض مع كاتشب');$('newPhone').value='777123456';$('newArea').value='fixture';$('createBtn').click();await settle();
          out.saveBlocked=$('ffbConfirmLayer').classList.contains('hidden')&&$('ffbParseStatus').textContent.includes('أكّد الفصل');
          const wrap=document.querySelector('#newItems ~ .ff-unified-wrapper');wrap.querySelectorAll('.actions button')[1].click();await settle();
          out.extra=wrap.textContent.includes('إضافة 1 × علبة كاتشب (100 ريال)');wrap.querySelector('[data-ff49-split]').click();await settle();
          out.unified=$('newItems').value==='1 برجر ابيض\\n1 كاتشب'&&!wrap.querySelector('[data-ff49-split]')&&wrap.textContent.includes('جاهز للمراجعة');
          data.orders=[{id:'late',branch_id:'fixture-cairo',driver_id:'d',phase:'on_way',status:'on_way'}];ff52LateOrderId='late';selfPermissions={create_order:true,edit_order:true};
          type('ff52LateItems',text);await window.ff75ReviewAddition($('ff52LateItems'));await settle();const late=$('ff75LateReview').querySelector('[data-ff49-split]');
          out.lateBlocked=!!late&&$('ff52LateSave').disabled;late?.click();await settle();out.late=$('ff52LateItems').value===lines&&!$('ff52LateSave').disabled;
          type('newItems',text);wrap.querySelectorAll('.actions button')[1].click();await settle();const old=wrap.querySelector('[data-ff49-split]');$('newItems').value='1 فرايز';old.click();await settle();out.stale=$('newItems').value==='1 فرايز';
          out.noWrites=!calls.some(x=>/submit|create|addition/.test(x));return out;
         }finally{type('ffbQuickInput','');type('ff52LateItems','');type('newItems',keep.draft);$('newPhone').value=keep.phone;$('newArea').value=keep.area;rpc=keep.rpc;toast=keep.toast;data.orders=keep.orders;ff49Catalog=keep.catalog;selfPermissions=keep.perms;ff52LateOrderId=null}
        }""")
        assert split and all(split.values()),split
        assert not errors,errors
        print(f'PASS A02 {width}px: actual manual cart/undo, official picker transfer, linked add-on, stale price rejection, zero writes; origin={"simulated" if inline else "native browser"}',flush=True)
        ctx.close()
    browser.close()
server.shutdown()
