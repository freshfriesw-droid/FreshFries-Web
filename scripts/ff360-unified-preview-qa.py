"""F6 unified manual reservation/change preview: real browser DOM; all RPCs synthetic."""
from pathlib import Path
from playwright.sync_api import sync_playwright
ROOT=Path(__file__).resolve().parents[1]
def main():
 with sync_playwright() as p:
  browser=p.chromium.launch(channel="chrome",headless=True)
  page=browser.new_page()
  page.set_content("""<main>
   <select id="ff49ReserveBranch"><option value="b1">b1</option><option value="b2">b2</option></select>
   <textarea id="ff49ReserveItems">1 fixture</textarea><button id="ff49ReserveSave"><span>save reservation</span></button>
   <textarea id="ff50RequestItems">1 fixture</textarea><button id="ff50RequestSave">save change</button>
   <select id="newBranch"><option value="b1">b1</option><option value="b2">b2</option></select>
   <textarea id="newItems">1 fixture</textarea><textarea id="ffbQuickInput">1 fixture</textarea>
   <div id="ff52LatePanel"><textarea id="ff52LateItems">1 fixture</textarea></div>
   <div data-ff-addition-order="order1"><textarea id="additionItemsInput">1 fixture</textarea></div>
  </main>""")
  page.evaluate("""() => {
   window.user={id:'synthetic'};window.data={role:'manager',orders:[{id:'order1',branch_id:'b1'},{id:'order2',branch_id:'b2'}]};window.ff28Epoch=1;window.canAction=action=>action==='edit_order';
   window.ff50RequestOrderId='order1';window.ff52LateOrderId='order2';window.activeAdditionForm='order1';window.ff49Catalog=[];window.ff49CatalogActor=null;window.ff49CatalogAt=0;
   window.calls=0;window.saves=[];window.delayed=false;window.rpc=async name=>{
    if(name!=='ff49_catalog')throw Error('unexpected RPC');calls++;
    if(delayed)return new Promise(r=>window.resolveCatalog=()=>r([]));return [];
   };
   window.ff49ParseItemsAndNotes=(t)=>({items:t==='invalid'?[]:[{name:t,qty:1,price:1}],errors:t==='invalid'?['fixture']:[]});
   window.ff75RenderReview=parsed=>'<p class="synthetic-review">'+(parsed.errors.length?'invalid':'preview')+'</p>';
   for(const id of ['ff49ReserveSave','ff50RequestSave'])document.getElementById(id).onclick=()=>saves.push(id);
  }""")
  page.add_script_tag(path=str(ROOT/'scripts/luxe-unified-order-inputs-20261123.js'))
  def area(id):return page.locator('#'+id)
  def review(id):return area(id).locator('xpath=following-sibling::*[1]').locator('.ff-unified-review')
  reserve='ff49ReserveItems'; change='ff50RequestItems'
  page.locator('#ff49ReserveSave span').click()
  review(reserve).locator('.synthetic-review').wait_for()
  assert page.evaluate('saves.length')==0
  area('ff49ReserveSave').click();assert page.evaluate('saves.length')==1
  area('ff49ReserveBranch').select_option('b2');assert review(reserve).is_hidden()
  area('ff49ReserveSave').click();review(reserve).locator('.synthetic-review').wait_for();assert page.evaluate('saves.length')==1
  area('ff49ReserveSave').click();assert page.evaluate('saves.length')==2
  area('ff50RequestSave').click();review(change).locator('.synthetic-review').wait_for()
  page.evaluate("ff50RequestOrderId='order2'")
  area('ff50RequestSave').click();review(change).locator('.synthetic-review').wait_for();assert page.evaluate('saves.length')==2
  area('ff50RequestSave').click();assert page.evaluate('saves.length')==3
  area(reserve).fill('invalid');area('ff49ReserveSave').click();review(reserve).locator('.synthetic-review').wait_for()
  area('ff49ReserveSave').click();assert page.evaluate('saves.length')==3
  area(reserve).fill('1 original');page.evaluate('delayed=true;resolveCatalog=null')
  area('ff49ReserveSave').click();page.wait_for_function('typeof resolveCatalog==="function"')
  area(reserve).fill('1 changed');page.evaluate('delayed=false;resolveCatalog()')
  page.wait_for_timeout(100);assert review(reserve).is_hidden()
  area('ff49ReserveSave').click();review(reserve).locator('.synthetic-review').wait_for();assert page.evaluate('saves.length')==3
  # No input or reset event accompanies this session generation change.
  area(reserve).fill('1 delayed');page.evaluate('delayed=true;resolveCatalog=null')
  area('ff49ReserveSave').click();page.wait_for_function('typeof resolveCatalog==="function"')
  page.evaluate('ff28Epoch++;delayed=false;resolveCatalog()')
  review(reserve).wait_for(state='hidden',timeout=3000)
  assert page.evaluate('saves.length')==3
  area('ff49ReserveSave').click();review(reserve).locator('.synthetic-review').wait_for()
  # Same account reset must discard approved preview and visible content.
  page.evaluate("window.dispatchEvent(new Event('ff-luxe-session-reset'))")
  assert review(reserve).is_hidden() and review(change).is_hidden()
  area('ff49ReserveSave').click();review(reserve).locator('.synthetic-review').wait_for();assert page.evaluate('saves.length')==3
  area(change).fill('1 pending');page.evaluate('delayed=true;resolveCatalog=null')
  area('ff50RequestSave').click();page.wait_for_function('typeof resolveCatalog==="function"')
  page.evaluate("window.dispatchEvent(new Event('ff-luxe-session-reset'));delayed=false;resolveCatalog()")
  page.wait_for_timeout(100);assert review(change).is_hidden() and page.evaluate('saves.length')==3
  # Permission changes must invalidate the old preview; preserve the existing
  # edit_order contract instead of inventing a separate role allow-list.
  page.evaluate("data.role='supervisor';canAction=a=>a==='edit_order'")
  area('ff50RequestSave').click();review(change).locator('.synthetic-review').wait_for()
  page.evaluate("canAction=()=>false")
  area('ff50RequestSave').click();assert page.evaluate('saves.length')==3
  page.evaluate("canAction=a=>a==='edit_order'")
  area('ff50RequestSave').click();review(change).locator('.synthetic-review').wait_for()
  area('ff50RequestSave').click();assert page.evaluate('saves.length')==4
  # Directly exercise the actual existing submit handler; no real service.
  html=(ROOT/'index.html').read_text(encoding='utf-8')
  start=html.index("$('ff50RequestSave').onclick=async()=>")
  end=html.index("document.addEventListener('click',async e=>",start)
  page.evaluate("""() => {
   window.$=id=>document.getElementById(id);
   document.body.insertAdjacentHTML('beforeend','<div id="ff50ChangeRequestBox"></div><input id="ff50RequestReason" value="synthetic reason">');
   window.ff360OperationalContext=()=>{const epoch=ff28Epoch;return ()=>epoch===ff28Epoch};
   window.ff360OperationalLease=()=>()=>{};
   window.ff360RequireOperationalAck=(x,e)=>{if(JSON.stringify(x)!==JSON.stringify(e))throw Error('ack mismatch');return x};
   window.ff50Refresh=async()=>{};window.toast=()=>{};
   window.submits=[];window.ff49LoadCatalog=async()=>delayed?new Promise(r=>window.resolveSave=()=>r(true)):true;
   const original=rpc;window.rpc=async(name,args)=>{if(name==='ff50_change_request'){submits.push(args);return {change_id:'11111111-1111-4111-8111-111111111111',status:'requested',difference:0}}return original(name)};
  }""")
  page.add_script_tag(content=html[start:end])
  area(change).fill('1 canonical')
  area('ff50RequestSave').click();review(change).locator('.synthetic-review').wait_for()
  page.evaluate('delayed=true;resolveSave=null')
  area('ff50RequestSave').click();page.wait_for_function('typeof resolveSave==="function"')
  page.evaluate("ff50RequestOrderId='order1';delayed=false;resolveSave()")
  page.wait_for_function("!document.getElementById('ff50RequestSave').disabled")
  assert page.evaluate('submits.length')==0
  area('ff50RequestSave').click();review(change).locator('.synthetic-review').wait_for()
  page.evaluate("ff49ParseItemsAndNotes=t=>({items:[{name:t,qty:1,price:2}],errors:[]})")
  area('ff50RequestSave').click()
  assert page.evaluate('submits.length')==0
  assert review(change).is_hidden()
  area('ff50RequestSave').click();review(change).locator('.synthetic-review').wait_for()
  area('ff50RequestSave').click();page.wait_for_function('submits.length===1')
  assert page.evaluate("submits[0].p_order==='order1'&&submits[0].p_items[0].price===2")
  page.wait_for_function("document.getElementById('ff50ChangeRequestBox').classList.contains('hidden')&&!document.getElementById('ff50RequestSave').disabled")
  # An item change carries items only: a typed note, phone or fee is refused, never dropped.
  for extra in ("notes:'call first'","meta:{phone:'777123456'}","meta:{fee:0}"):
   page.evaluate("()=>{window.messages=[];window.toast=m=>messages.push(m);window.ff49ParseItemsAndNotes=t=>({items:[{name:t,qty:1,price:2}],errors:[],"+extra+"})}")
   area(change).fill('1 '+extra[:5]);page.evaluate("document.getElementById('ff50ChangeRequestBox').classList.remove('hidden')")
   area('ff50RequestSave').click();review(change).locator('.synthetic-review').wait_for()
   area('ff50RequestSave').click();page.wait_for_function('messages.length===2',timeout=5000)
   assert 'اكتب الأصناف فقط' in page.evaluate('messages[1]'),extra
   assert page.evaluate('submits.length')==1,extra
  # Keep the form unchanged while a catalog refresh changes the quoted price.
  # Run the actual reservation handler, including its post-load evidence check.
  start=html.index("$('ff49ReserveSave').onclick=async()=>")
  end=html.index("document.addEventListener('click',async event=>",start)
  page.evaluate("""() => {
   data.role='manager';window.ff49ReserveBusy=false;window.reservations=[];
   for(const name of ['Name','Phone','Notes','Pickup']){
    const field=document.createElement('input');field.id='ff49Reserve'+name;document.body.append(field);
   }
   window.ff27Submit=async(kind,args)=>reservations.push({kind,args});
   window.ff49RefreshReservations=async()=>{};
   window.quote=2;window.ff49ParseItemsAndNotes=t=>({items:[{name:t,qty:1,price:quote}],errors:[],meta:{},notes:''});
  }""")
  page.add_script_tag(content=html[start:end])
  area(reserve).fill('1 reservation')
  area('ff49ReserveSave').click();review(reserve).locator('.synthetic-review').wait_for()
  page.evaluate('delayed=true;resolveSave=null')
  area('ff49ReserveSave').click();page.wait_for_function('typeof resolveSave==="function"')
  page.evaluate('quote=3;delayed=false;resolveSave()')
  page.wait_for_function('!ff49ReserveBusy')
  assert page.evaluate('reservations.length')==0 and review(reserve).is_hidden()
  assert area(reserve).input_value()=='1 reservation'
  area('ff49ReserveSave').click();review(reserve).locator('.synthetic-review').wait_for()
  assert page.evaluate('reservations.length')==0
  area('ff49ReserveSave').click();page.wait_for_function('reservations.length===1')
  assert page.evaluate("reservations[0].kind==='reservation'&&reservations[0].args.p_items[0].price===3")
  page.evaluate("data.role='supervisor'")
  print("PASS F6 delayed epoch, changed reservation quote and explicit re-review",flush=True)
  # The same physical editor can be reused for another order or branch.
  # A stale open menu must not apply its tiles or undo to that destination.
  page.evaluate("""() => {
   window.rpc=async name=>name==='ff49_catalog'?[{id:'fixture',name:'fixture',price:1,active:true}]:null;
   window.ff49ParseItemsAndNotes=t=>({items:t.trim()?[{name:'fixture',qty:Number(t.split(' ')[0])||1,price:1}]:[],errors:[]});
   window.ffLuxePhotoMenu={categories(){},normalize:s=>s,category:()=> 'الكل',createTile(i,c){const element=document.createElement('button');element.id='fixtureMenuTile';element.textContent=i.name;element.onclick=c.onAdd;return {element}}};
  }""")
  area(change).fill('1 fixture');page.evaluate("ff50RequestOrderId='order1'")
  area(change).locator('xpath=following-sibling::*[1]').get_by_text('🍟 المنيو التفاعلي').click()
  area('fixtureMenuTile').wait_for()
  page.evaluate("ff50RequestOrderId='order2';document.getElementById('fixtureMenuTile').click()")
  assert area(change).input_value()=='1 fixture' and not area('ffUnifiedMenuDialog').is_visible()
  area(change).locator('xpath=following-sibling::*[1]').get_by_text('🍟 المنيو التفاعلي').click()
  area('fixtureMenuTile').wait_for();area('fixtureMenuTile').click()
  assert area(change).input_value()=='2 fixture'
  page.evaluate("ff50RequestOrderId='order1';document.getElementById('ffUnifiedMenuUndo').click()")
  assert area(change).input_value()=='2 fixture' and not area('ffUnifiedMenuDialog').is_visible()
  assert page.evaluate("!ffLuxeOrderText.canUndo(document.getElementById('ff50RequestItems'))")
  area(reserve).fill('1 fixture')
  # Supervisor was intentionally used for the preceding edit-order permission test.
  area(reserve).locator('xpath=following-sibling::*[1]').get_by_text('🍟 المنيو التفاعلي').click()
  assert not area('ffUnifiedMenuDialog').is_visible()
  page.evaluate("data.role='manager'")
  area(reserve).locator('xpath=following-sibling::*[1]').get_by_text('🍟 المنيو التفاعلي').click()
  area('fixtureMenuTile').wait_for()
  page.evaluate("document.getElementById('ff49ReserveBranch').value='b1';document.getElementById('fixtureMenuTile').click()")
  assert area(reserve).input_value()=='1 fixture' and not area('ffUnifiedMenuDialog').is_visible()
  page.evaluate("""() => {window.rpc=()=>new Promise(r=>window.resolveMenu=()=>r([{id:'late',name:'late',price:1,active:true}]));window.resolveMenu=null;ff49Catalog=[]}""")
  area(change).locator('xpath=following-sibling::*[1]').get_by_text('🍟 المنيو التفاعلي').click()
  page.wait_for_function('typeof resolveMenu==="function"')
  page.evaluate("ff50RequestOrderId='order2';resolveMenu()")
  page.wait_for_function("!document.getElementById('ffUnifiedMenuDialog').open")
  assert page.evaluate('ff49Catalog.length')==0
  print("PASS F6 stale menu tile, cross-order undo, branch change and delayed catalog denial",flush=True)
  # Opening the same area twice has distinct leases even when scope matches.
  page.evaluate("""() => {
   window.menuReplies=[];window.rpc=()=>new Promise(r=>menuReplies.push(r));
  }""")
  area(change).locator('xpath=following-sibling::*[1]').get_by_text('🍟 المنيو التفاعلي').click()
  page.wait_for_function('menuReplies.length===1')
  area('ffUnifiedMenuClose').click()
  area(change).locator('xpath=following-sibling::*[1]').get_by_text('🍟 المنيو التفاعلي').click()
  page.wait_for_function('menuReplies.length===2')
  page.evaluate("menuReplies[1]([{id:'fixture',name:'fixture',price:1,active:true}])")
  area('fixtureMenuTile').wait_for()
  page.evaluate("menuReplies[0]([{id:'obsolete',name:'obsolete',price:1,active:true}])")
  page.wait_for_timeout(100)
  assert area('ffUnifiedMenuDialog').is_visible() and area('fixtureMenuTile').inner_text()=='fixture'
  assert 'تعذر' not in area('ffUnifiedMenuStatus').inner_text()
  page.evaluate("window.oldMenuTile=document.getElementById('fixtureMenuTile')")
  area('ffUnifiedMenuClose').click()
  area(change).locator('xpath=following-sibling::*[1]').get_by_text('🍟 المنيو التفاعلي').click()
  page.wait_for_function('menuReplies.length===3')
  page.evaluate("menuReplies[2]([{id:'fixture',name:'fixture',price:1,active:true}])")
  area('fixtureMenuTile').wait_for()
  before=area(change).input_value()
  page.evaluate('oldMenuTile.click()')
  assert area(change).input_value()==before and area('ffUnifiedMenuDialog').is_visible()
  area('ffUnifiedMenuClose').click()
  print("PASS F6 same-context reopen, obsolete response and stale detached control",flush=True)
  # The same editor is also used by the native order cart and both addition forms.
  page.evaluate("""() => {
   data.role='manager';canAction=a=>['create_order','edit_order'].includes(a);
   data.orders=[{id:'order1',branch_id:'b1',phase:'assigned',driver_id:'d1',cashier_stage:'waiting'},{id:'order2',branch_id:'b2',phase:'on_way',driver_id:'d2'}];
   activeAdditionForm='order1';ff52LateOrderId='order2';
   rpc=async()=>[{id:'fixture',name:'fixture',price:1,active:true}];
  }""")
  for target in ('newItems','ffbQuickInput','additionItemsInput','ff52LateItems'):
   area(target).fill('1 fixture')
   area(target).locator('xpath=following-sibling::*[1]').get_by_text('🍟 المنيو التفاعلي').click()
   area('fixtureMenuTile').wait_for()
   if target in ('newItems','ffbQuickInput'):
    page.evaluate("document.getElementById('newBranch').value='b2';document.getElementById('fixtureMenuTile').click()")
    page.evaluate("document.getElementById('newBranch').value='b1'")
   elif target=='additionItemsInput':
    page.evaluate("activeAdditionForm='order2';document.getElementById('fixtureMenuTile').click();activeAdditionForm='order1'")
   else:
    page.evaluate("ff52LateOrderId=null;document.getElementById('fixtureMenuTile').click();ff52LateOrderId='order2'")
   assert area(target).input_value()=='1 fixture' and not area('ffUnifiedMenuDialog').is_visible(), target
  page.evaluate("""() => {
   const a=document.getElementById('newItems');ffLuxeOrderText.appendText(a,{name:'fixture',price:1},1);
  }""")
  assert area('newItems').input_value()=='2 fixture'
  assert page.evaluate("ffLuxeOrderText.canUndo(document.getElementById('newItems'))")
  area('newBranch').select_option('b2')
  assert page.evaluate("!ffLuxeOrderText.canUndo(document.getElementById('newItems'))")
  area('newBranch').select_option('b1')
  assert page.evaluate("!ffLuxeOrderText.canUndo(document.getElementById('newItems'))")
  # Same-name lines with distinct notes or prices are separate cart choices.
  page.evaluate("""() => {
   ff49ParseItemsAndNotes=t=>({items:t.trim()?[{name:'fixture',qty:Number(t.split(' ')[0])||1,
    price:t.includes('|')?2:1,item_notes:t.includes('note')?t.slice(t.indexOf('note')):''}]:[],errors:[]});
   ffLuxePhotoMenu.createTile=(item,c)=>{
    const element=document.createElement('button');element.id='fixtureMinus';
    element.textContent='minus';element.onclick=c.onRemove;return {element}
   };
  }""")
  cart=area('newItems')
  def open_cart(raw):
   cart.fill(raw)
   cart.locator('xpath=following-sibling::*[1]').get_by_text('🍟 المنيو التفاعلي').click()
   area('fixtureMinus').wait_for()
  raw='1 fixture\n1 fixture note A\n1 fixture | 2'
  open_cart(raw)
  area('fixtureMinus').click()
  assert cart.input_value()=='1 fixture note A\n1 fixture | 2',cart.input_value()
  area('fixtureMinus').click()
  assert cart.input_value()=='1 fixture note A\n1 fixture | 2'
  assert 'السطر' in area('ffUnifiedMenuStatus').inner_text()
  area('ffUnifiedMenuUndo').click()
  assert cart.input_value()==raw
  area('ffUnifiedMenuClose').click()
  raw='1 fixture note A\n1 fixture note B'
  open_cart(raw)
  area('fixtureMinus').click()
  assert cart.input_value()==raw
  first=page.get_by_role('button',name='تقليل سطر 1 fixture',exact=True)
  page.evaluate("window.oldFirst=document.querySelector('#ffUnifiedMenuDraft button')")
  first.click()
  assert cart.input_value()=='1 fixture note B'
  page.evaluate("oldFirst.click()")
  assert cart.input_value()=='1 fixture note B'
  page.evaluate("document.getElementById('newItems').value='2 fixture note C'")
  first.click()
  assert cart.input_value()=='2 fixture note C'
  first.click()
  assert cart.input_value()=='1 fixture note C'
  area('ffUnifiedMenuClose').click()
  print('PASS F6 separate notes, prices, undo, stale cart controls and draft replacement',flush=True)
  print("PASS F6 native cart undo and four additional editor scopes",flush=True)
  browser.close()
  print("PASS F6 sibling preview, exact branch/order scope, invalid input, changed text and same-session reset",flush=True)
if __name__=="__main__":main()
