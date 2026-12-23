/* Unified menu + FF75 parser preview for every manual order-items input. */
(function(){
'use strict';
const targets=[
 {id:'ffbQuickInput',label:'الطلب الجديد'},
 {id:'newItems',label:'أصناف الطلب الجديد'},
 {id:'ff49ReserveItems',label:'حجز الاستلام',save:'ff49ReserveSave'},
 {id:'ff50RequestItems',label:'طلب تعديل الأصناف',save:'ff50RequestSave'},
 {id:'ff52LateItems',label:'إضافة بعد خروج الموصل'},
 {id:'additionItemsInput',label:'إضافة أصناف الطلب'}
];
const $=id=>document.getElementById(id);
const make=(tag,value)=>{const x=document.createElement(tag);if(value!=null)x.textContent=String(value);return x;};
const mod=document.createElement('dialog');mod.id='ffUnifiedMenuDialog';mod.style.cssText='width:min(95vw,670px);max-height:90vh;overflow:auto;border:2px solid #c72439;border-radius:16px;padding:16px;direction:rtl;background:#fff;color:#111';
mod.innerHTML='<h2>🍟 المنيو التفاعلي · فريش فرايز</h2><p>اضغط الصنف لإضافة قطعة، وعدّل العدد من + و−. تُضاف الأصناف إلى نفس محلل الطلب المعتمد.</p>'+
'<input id="ffUnifiedMenuSearch" type="search" placeholder="ابحث عن صنف أو عرض" style="width:100%;padding:10px;margin:5px 0 10px">'+
'<div id="ffUnifiedMenuStatus" role="status"></div><div id="ffUnifiedMenuDraft" aria-label="أسطر السلة"></div><div id="ffUnifiedMenuList" style="display:grid;grid-template-columns:repeat(auto-fill,minmax(190px,1fr));gap:8px"></div>'+
'<div class="actions"><button type="button" id="ffUnifiedMenuReview" class="primary">🔎 تحليل الأصناف ومعاينتها</button><button type="button" id="ffUnifiedMenuUndo" class="outline" disabled>تراجع عن آخر تعديل</button><button type="button" id="ffUnifiedMenuClose" class="outline">إغلاق</button></div>';
document.body.append(mod);
const categoryBar=make('div');categoryBar.id='ffUnifiedMenuCategories';categoryBar.className='ffl-picker-categories';
const menuList=$('ffUnifiedMenuList');menuList.removeAttribute('style');menuList.className='ffl-picker-grid';
menuList.before(categoryBar);

let catalog=[],active=null,dialogScope=null,dialogTicket=null,request=0,activeCategory='الكل';
let drafts=new WeakMap(),reviews=new WeakMap(),previewSeq=new WeakMap(),generation=0;
function previewScope(area){
 const actor=typeof user!=='undefined'?user?.id:null;
 const role=typeof data!=='undefined'?data?.role:null;
 if(!actor||!role)return null;
 if(area.id==='ff49ReserveItems'&&!['manager','customer_service'].includes(role))return null;
 if(area.id==='ff50RequestItems'&&(typeof canAction!=='function'||!canAction('edit_order')))return null;
 const epoch=typeof ff28Epoch!=='undefined'?ff28Epoch:null;
 let target=null,branch=null;
 if(['ffbQuickInput','newItems'].includes(area.id)){
  if(!['manager','customer_service'].includes(role)||typeof canAction!=='function'||!canAction('create_order'))return null;
  branch=$('newBranch')?.value;
 }else if(area.id==='ff49ReserveItems'){
  branch=$('ff49ReserveBranch')?.value;
 }else if(['ff50RequestItems','ff52LateItems','additionItemsInput'].includes(area.id)){
  if(typeof canAction!=='function'||!canAction('edit_order'))return null;
  if(area.id!=='ff50RequestItems'&&!['manager','customer_service'].includes(role))return null;
  target=area.id==='ff50RequestItems'?(typeof ff50RequestOrderId!=='undefined'?ff50RequestOrderId:null):area.id==='ff52LateItems'?(typeof ff52LateOrderId!=='undefined'?ff52LateOrderId:null):(typeof activeAdditionForm!=='undefined'?activeAdditionForm:null);
  const order=(data?.orders||[]).find(o=>o.id===target);
  branch=order?.branch_id;
  if(!target||!order)return null;
  if(area.id==='additionItemsInput'&&(area.closest('[data-ff-addition-order]')?.dataset.ffAdditionOrder!==target||order.phase!=='assigned'||order.cashier_stage==='handed_over'||!order.driver_id))return null;
  if(area.id==='ff52LateItems'&&(!['on_way','arrived'].includes(order.phase)||$('ff52LatePanel')?.classList.contains('hidden')))return null;
 }else return null;
 if(!branch)return null;
 return JSON.stringify([actor,role,epoch,generation,area.id,target,branch]);
}
const boundArea=area=>['ffbQuickInput','newItems','ff49ReserveItems','ff50RequestItems','ff52LateItems','additionItemsInput'].includes(area?.id);
function menuContext(area){return previewScope(area)}
function dialogCurrent(area=active,scope=dialogScope,ticket=dialogTicket){
 return !!area?.isConnected&&mod.open&&active===area&&ticket!==null&&ticket===dialogTicket&&scope!==null&&scope===dialogScope&&menuContext(area)===scope;
}
function closeMenu(){
 active=null;dialogScope=null;dialogTicket=null;
 if(mod.open)mod.close();
}
function ensureDialog(){if(dialogCurrent())return true;closeMenu();return false}
function clearPreview(area){
 drafts.delete(area);previewSeq.set(area,Symbol('preview revision'));
 const block=reviews.get(area);if(block){block.hidden=true;block.replaceChildren()}
}
// The parser accepts list bullets and invisible marks copied from chat apps before the quantity.
// The cart must find and edit the same lines, otherwise a submitted item would be missing from it.
const quantityStart=/^([\s\u200b\u200e\u200f\u202a-\u202e\u2060\u2066-\u2069\ufeff•·▪●*–—-]*)[0-9٠-٩۰-۹]+(?:\.[0-9٠-٩۰-۹]+)?/u;
// Resolve quantity lines with the same parser used by submission.
// Preserve original notes, aliases, whitespace and explicit prices.
function itemRows(area){
 const rows=[];
 for(const [index,raw] of area.value.split(/\r?\n/).entries()){
  if(!quantityStart.test(raw))continue;
  const parsed=ff49ParseItemsAndNotes(raw,{allowPartial:true});
  if(parsed.errors.length||parsed.items.length!==1)continue;
  const item=parsed.items[0];
  rows.push({index,name:item.name,qty:item.qty,price:Number(item.price),notes:item.item_notes||''});
 }
 return rows;
}
let undoDrafts=new WeakMap();
function clearUndo(area){undoDrafts.delete(area)}
function canUndo(area){const old=area&&undoDrafts.get(area);return !!area?.isConnected&&!!old&&old.after===area.value&&(!boundArea(area)||(old.scope!==null&&old.scope===previewScope(area)))}
function undo(area){if(!canUndo(area))return false;const previous=undoDrafts.get(area);clearUndo(area);area.value=previous.before;area.dispatchEvent(new Event('input',{bubbles:true}));return true}
function appendText(area,item,delta,lineIndex=null){
 if(!area?.isConnected)return;
 if(delta!==1&&delta!==-1)throw Error('تغيير كمية غير صالح');
 const name=typeof item==='string'?item:item?.name;
 if(!name)throw Error('الصنف غير متاح');
 const scope=boundArea(area)?previewScope(area):null;
 if(boundArea(area)&&!scope)throw Error('تغير نطاق المسودة؛ حدد الفرع أو الطلب من جديد');
 const before=area.value;
 if(ff49ParseItemsAndNotes(before,{allowPartial:true,allowEmpty:true}).errors.length)throw Error('صحح الأسطر غير الواضحة قبل تعديل السلة');
 const lines=before.split(/\r?\n/),matches=itemRows(area).filter(row=>row.name===name);
 const total=matches.reduce((sum,row)=>sum+row.qty,0);
 // A tile represents the catalog price without a line note. Do not silently
 // remove a different customization just because it happens to be last.
 const plain=typeof item==='object'?matches.find(row=>!row.notes&&row.price===Number(item.price)):null;
 // Legacy name-only callers select the last line; UI tiles pass catalog objects.
 let last=lineIndex!==null?matches.find(row=>row.index===lineIndex):typeof item==='string'?matches.at(-1):plain;
 if(lineIndex!==null&&!last)throw Error('تغيرت السلة؛ أعد المحاولة');
 if(delta>0&&total>=99)return;
 if(lineIndex===null&&!last&&delta<0&&typeof item==='object'){
  last=matches.at(-1);
  if(last&&matches.some(row=>row.notes!==last.notes||row.price!==last.price))throw Error('للصنف أكثر من خيار. عدّل الكمية من السطر المطلوب في السلة.');
 }
 if(delta>0){
  if(last)lines[last.index]=lines[last.index].replace(quantityStart,(_,space)=>space+String(last.qty+1));
  else if(lines.length===1&&!lines[0])lines[0]='1 '+name;
  else lines.push('1 '+name);
 }else if(last){
  if(last.qty===1)lines.splice(last.index,1);
  else lines[last.index]=lines[last.index].replace(quantityStart,(_,space)=>space+String(last.qty-1));
 }else return;
 const after=lines.join('\n');
 if(after===before)return;
 area.value=after;area.dispatchEvent(new Event('input',{bubbles:true}));
 if(area.isConnected&&area.value===after&&(!boundArea(area)||previewScope(area)===scope))undoDrafts.set(area,{before,after,scope});
 area.dispatchEvent(new Event('ff-cart-edit',{bubbles:true}));
}
function previewEvidence(parsed){return JSON.stringify([parsed.items,parsed.notes??'',parsed.meta??{}])}
function reviewMatches(area,parsed){
 const prev=area&&drafts.get(area);
 return !!prev&&prev.valid&&prev.scope===previewScope(area)&&prev.text===area.value&&prev.evidence===previewEvidence(parsed);
}
window.ffLuxeOrderText=Object.freeze({itemRows,appendText,undo,canUndo,clearUndo,reviewMatches,clearPreview});
async function loadMenu(stillCurrent=()=>true){
 const token=++request,actor=typeof user!=='undefined'?user?.id:null,session=generation;
 if(!actor)throw Error('سجل الدخول أولًا');
 const rows=await rpc('ff49_catalog');
 if(token!==request||actor!==user?.id||session!==generation||!stillCurrent())throw Error('تغيرت جلسة أو عملية تحميل المنيو');
 if(!Array.isArray(rows))throw Error('تعذر قراءة أصناف المنيو');
 ff49Catalog=rows;ff49CatalogActor=actor;ff49CatalogAt=Date.now();
 catalog=rows.filter(x=>x?.name&&x?.id&&x.active!==false);
 return catalog;
}
let cartRender=0;
function render(){
 const box=$('ffUnifiedMenuList');box.replaceChildren();
 if(!ensureDialog())return;
 const area=active,scope=dialogScope,ticket=dialogTicket;
 const revision=++cartRender,shown=area.value;
 const current=()=>{
  if(revision!==cartRender)return false;
  if(!dialogCurrent(area,scope,ticket)){if(dialogTicket===ticket)closeMenu();return false}
  if(area.value!==shown){
   render();
   $('ffUnifiedMenuStatus').textContent='تغيّرت السلة. راجع الكميات ثم أعد المحاولة.';
   return false;
  }
  return true;
 };
 const ui=window.ffLuxePhotoMenu;
 if(!ui){$('ffUnifiedMenuStatus').textContent='تعذر تحميل المنيو المصور؛ حدث الصفحة';return}
 const tabs=$('ffUnifiedMenuCategories'),oldScroll=tabs.scrollLeft;
 ui.categories(tabs,catalog,activeCategory,value=>{if(current()){activeCategory=value;render()}});tabs.scrollLeft=oldScroll;
 const term=ui.normalize($('ffUnifiedMenuSearch').value);
 const filtered=catalog.filter(i=>(activeCategory==='الكل'||ui.category(i)===activeCategory)&&(!term||ui.normalize(i.name+' '+(i.category||'')).includes(term)));
 $('ffUnifiedMenuUndo').disabled=!canUndo(active);
 const quantities=new Map(),rows=itemRows(active);
 const draft=$('ffUnifiedMenuDraft');draft.replaceChildren();
 for(const row of rows){
  quantities.set(row.name,(quantities.get(row.name)||0)+row.qty);
  const line=make('div');line.className='ffb-v2-cartline';
  const title=make('span',row.name+' · '+row.qty+' × '+row.price+' ريال'+(row.notes?' — '+row.notes:''));
  const minus=make('button','−'),plus=make('button','+');
  for(const [button,delta,label] of [[minus,-1,'تقليل سطر'],[plus,1,'زيادة سطر']]){
   button.type='button';button.className='outline';button.setAttribute('aria-label',label+' '+(row.index+1)+' '+row.name);
   button.onclick=()=>{if(!current())return;try{appendText(area,{name:row.name,price:row.price},delta,row.index);render()}catch(e){$('ffUnifiedMenuStatus').textContent=e.message}};
  }
  line.append(title,minus,plus);draft.append(line);
 }
 const total=catalog.reduce((sum,item)=>sum+(quantities.get(item.name)||0),0);
 $('ffUnifiedMenuStatus').textContent=filtered.length+' صنف/عرض · المختار '+total+' قطعة · '+(active.dataset.ffUnifiedLabel||'');
 if(!filtered.length){box.append(make('p','لا توجد أصناف مطابقة للبحث أو القسم'));return}
 for(const item of filtered){
  const quantity=quantities.get(item.name)||0;
  const change=delta=>{if(!current())return;try{appendText(area,item,delta);render()}catch(e){$('ffUnifiedMenuStatus').textContent=e.message}};
  const picker=ui.createTile(item,{quantity,onAdd:()=>change(1),onRemove:()=>change(-1)});
  box.append(picker.element);
 }
}
async function show(area){
 if(!area?.isConnected)return;
 const scope=menuContext(area);if(!scope){if(typeof toast==='function')toast('حدد الفرع أو الطلب والصلاحية المناسبة أولًا');return}
 if(mod.open)closeMenu();
 const ticket=Symbol('menu opening');
 active=area;dialogScope=scope;dialogTicket=ticket;activeCategory='الكل';$('ffUnifiedMenuSearch').value='';$('ffUnifiedMenuStatus').textContent='جارٍ تحميل المنيو...';
 catalog=[];$('ffUnifiedMenuList').replaceChildren();$('ffUnifiedMenuDraft').replaceChildren();categoryBar.replaceChildren();$('ffUnifiedMenuReview').disabled=true;$('ffUnifiedMenuUndo').disabled=true;
 mod.showModal();
 const current=()=>dialogCurrent(area,scope,ticket);
 try{await loadMenu(current);if(current()){render();$('ffUnifiedMenuReview').disabled=false}else if(dialogTicket===ticket)closeMenu()}catch(e){if(current())$('ffUnifiedMenuStatus').textContent='تعذر جلب المنيو: '+String(e.message||e);else if(dialogTicket===ticket)closeMenu()}

}
async function preview(area){
 if(!area?.isConnected)return false;
 if(['additionItemsInput','ff52LateItems'].includes(area.id)){
  if(typeof window.ff75ReviewAddition!=='function'){if(typeof toast==='function')toast('تعذر تحميل معاينة الإضافة؛ حدث الصفحة');return false}
  return window.ff75ReviewAddition(area);
 }
 const block=reviews.get(area);
 if(!block?.isConnected)return false;
 clearPreview(area);
 const scope=previewScope(area),content=area.value,seq=previewSeq.get(area);
 block.hidden=false;
 if(!scope){block.textContent='حدد الفرع أو الطلب وسجل الدخول بالصلاحية المناسبة أولًا';return false}
 block.textContent='جاري التحليل والمعاينة...';
 const current=()=>area.isConnected&&block.isConnected&&reviews.get(area)===block&&previewSeq.get(area)===seq&&previewScope(area)===scope&&area.value===content;
 try{
  await loadMenu(current);
  if(!current()){if(previewSeq.get(area)===seq)clearPreview(area);return false}
  if(typeof ff49ParseItemsAndNotes!=='function'||typeof window.ff75RenderReview!=='function')throw Error('محلل FF75 غير متاح');
  const parsed=ff49ParseItemsAndNotes(content,{allowPartial:true});
  if(!current())return false;
  block.innerHTML=window.ff75RenderReview(parsed,area.dataset.ffUnifiedLabel||'الطلب');
  const valid=parsed.errors.length===0&&parsed.items.length>0;
  drafts.set(area,{text:content,scope,valid,evidence:previewEvidence(parsed)});
  if(!valid){const message=make('strong','صحح السطور الغامضة أو غير الصالحة قبل الإرسال.');block.append(message)}
  return valid;
 }catch(e){if(current())block.textContent='تعذر التحليل: '+String(e.message||e);else if(previewSeq.get(area)===seq)clearPreview(area);return false}
}
function attach(area,info){
 if(!area||area.dataset.ffUnified==='1')return;
 area.dataset.ffUnified='1';area.dataset.ffUnifiedLabel=info.label;
 const wrapper=make('div');wrapper.className='ff-unified-wrapper';wrapper.style.cssText='margin:8px 0;padding:10px;border:1px solid #d52a3a;border-radius:11px';
 const actions=make('div');actions.className='actions';actions.style.cssText='margin:5px 0;display:flex;flex-wrap:wrap;gap:7px';
 const menu=make('button','🍟 المنيو التفاعلي');menu.type='button';menu.className='outline';
 const analyze=make('button','🔎 تحليل ومعاينة موحدة');analyze.type='button';analyze.className='outline';
 menu.onclick=()=>void show(area);analyze.onclick=()=>void preview(area);
 actions.append(menu);if(!['additionItemsInput','ff52LateItems'].includes(info.id))actions.append(analyze);
 const review=make('div');review.className='ff-unified-review';review.setAttribute('role','status');review.hidden=true;
 wrapper.append(actions,review);
 area.insertAdjacentElement('afterend',wrapper);reviews.set(area,review);
 area.addEventListener('input',()=>{clearPreview(area);clearUndo(area);if(active===area)$('ffUnifiedMenuUndo').disabled=true});
}
function scan(){for(const info of targets)attach($(info.id),info)}
const watcher=new MutationObserver(()=>{if(!document.hidden)scan()});
watcher.observe(document.body,{childList:true,subtree:true});
scan();
$('ffUnifiedMenuSearch').addEventListener('input',render);
$('ffUnifiedMenuClose').onclick=closeMenu;
$('ffUnifiedMenuUndo').onclick=()=>{if(ensureDialog())undo(active);render()};
$('ffUnifiedMenuReview').onclick=async()=>{if(!ensureDialog())return;const area=active;closeMenu();await preview(area)};
document.addEventListener('click',event=>{
 const id=event.target?.closest?.('button')?.id;
 if(id!=='ff49ReserveSave'&&id!=='ff50RequestSave')return;
 const area=$(id==='ff49ReserveSave'?'ff49ReserveItems':'ff50RequestItems');
 const prev=area&&drafts.get(area),scope=area&&previewScope(area);
 if(!area||!scope||!prev||prev.scope!==scope||prev.text!==area.value||!prev.valid){
  event.preventDefault();event.stopImmediatePropagation();
  if(!area)return;
  void preview(area).then(ok=>{
   if(ok&&typeof toast==='function')toast('تم تحليل الأصناف؛ راجع المعاينة ثم اضغط حفظ مرة أخرى');
  });
 }
},true);
document.addEventListener('change',event=>{
 const ids=event.target?.id==='ff49ReserveBranch'?['ff49ReserveItems']:event.target?.id==='newBranch'?['newItems','ffbQuickInput']:[];
 for(const id of ids){const area=$(id);if(area){clearPreview(area);clearUndo(area);if(active===area)closeMenu()}}
});
window.addEventListener('ff-luxe-session-reset',()=>{request++;generation++;active=null;dialogScope=null;dialogTicket=null;catalog=[];drafts=new WeakMap();undoDrafts=new WeakMap();previewSeq=new WeakMap();for(const info of targets){const area=$(info.id);if(area)clearPreview(area)}$('ffUnifiedMenuList').replaceChildren();$('ffUnifiedMenuDraft').replaceChildren();categoryBar.replaceChildren();$('ffUnifiedMenuStatus').textContent='';$('ffUnifiedMenuReview').disabled=true;$('ffUnifiedMenuUndo').disabled=true;if(mod.open)mod.close()});
})();