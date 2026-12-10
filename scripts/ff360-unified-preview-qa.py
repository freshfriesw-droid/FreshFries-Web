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
  </main>""")
  page.evaluate("""() => {
   window.user={id:'synthetic'};window.data={role:'manager',orders:[{id:'order1',branch_id:'b1'},{id:'order2',branch_id:'b2'}]};window.ff28Epoch=1;window.canAction=action=>action==='edit_order';
   window.ff50RequestOrderId='order1';window.ff49Catalog=[];window.ff49CatalogActor=null;window.ff49CatalogAt=0;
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
  browser.close()
  print("PASS F6 sibling preview, exact branch/order scope, invalid input, changed text and same-session reset",flush=True)
if __name__=="__main__":main()
