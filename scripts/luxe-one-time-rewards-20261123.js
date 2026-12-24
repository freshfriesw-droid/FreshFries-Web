/* Single-use gifts/compensation/hospitality codes. Issuance manager-only, redemption atomic. */
(function(){
'use strict';
const $=id=>document.getElementById(id);
const el=(tag,txt)=>{const x=document.createElement(tag);if(txt!==undefined)x.textContent=String(txt);return x};
const role=()=>typeof data!=='undefined'?data?.role:'';
const authed=()=>typeof user!=='undefined'&&!!user?.id;
const canRedeem=()=>authed()&&['manager','customer_service','cashier'].includes(role());
const authManager=()=>authed()&&role()==='manager';
let catalog=[],issueQuantities=new Map(),issued='',redeemCode='',chosen=null,redeemMode='',token=null,submitBusy=false;
const css=el('style');
css.textContent='#ffRewardManager,#ffRewardService,#ffRewardCashier{border:2px solid #c62239;border-radius:15px;padding:15px;margin:12px 0;background:var(--ffb-surface,#fff);direction:rtl}'+
'.ff-reward-form{display:flex;gap:9px;flex-wrap:wrap;align-items:end}.ff-reward-form label{flex:1 1 130px;display:grid;gap:6px;font-weight:850}'+
'#ffRewardManagerItems{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:8px;margin:10px 0}'+
'.ff-reward-item{border:1px solid #ddd;border-radius:10px;padding:9px;display:grid;gap:7px}.ff-reward-count{display:flex;justify-content:space-between;align-items:center;gap:8px}'+
'.ff-reward-count button{min-height:40px;min-width:46px;font-weight:900}#ffRewardRedeemDialog{width:min(95vw,550px);max-height:90vh;overflow:auto;background:#fff;color:#111;border:2px solid #ce2b43;border-radius:16px;padding:17px;direction:rtl}'+
'#ffRewardResult{font-size:22px;font-weight:900;overflow-wrap:anywhere;color:#9e1331;padding:10px}';
document.head.append(css);
const manager=el('section');manager.id='ffRewardManager';manager.hidden=true;
manager.innerHTML='<h2>🎟️ أكواد التعويض والجوائز والضيافة</h2>'+
'<p class="muted">كل كود خاص بعميل واحد، صالح للاستخدام مرة واحدة في أي فرع، ويمنح الأصناف المحددة مجانًا. يتحمل العميل أجرة التوصيل إن كانت محددة.</p>'+
'<form id="ffRewardIssueForm">'+
'<div class="ff-reward-form"><label>نوع الكود<select name="kind"><option value="compensation">تعويض</option><option value="prize">جائزة</option><option value="hospitality">ضيافة</option></select></label>'+
'<label>اسم العميل<input name="name" required minlength="2" maxlength="100"></label>'+
'<label>رقم الهاتف<input name="phone" required inputmode="tel" maxlength="30"></label>'+
'<label>انتهاء الصلاحية (اختياري)<input name="expiry" type="date"></label></div>'+
'<h3>أصناف الكود من المنيو</h3><input id="ffRewardItemSearch" aria-label="البحث عن صنف للكود" placeholder="🔎 ابحث عن صنف" autocomplete="off">'+
'<div id="ffRewardManagerItems"></div><button class="primary" type="submit" id="ffRewardIssue">إصدار كود جديد</button></form>'+
'<p id="ffRewardIssueStatus" role="status"></p><div id="ffRewardResult"></div>'+
'<div class="actions"><button id="ffRewardCodesRefresh" class="outline" type="button">📋 الأكواد الصادرة</button></div>'+
'<div id="ffRewardCodesList"></div>'+
'<h3>📊 تقرير التعويضات والجوائز والضيافة</h3><p class="muted">حسب اليوم التشغيلي لإصدار الكود. الأصناف بالعدد فقط؛ لا يحسب التقرير تكلفتها.</p>'+
'<form id="ffRewardReportForm"><div class="ff-reward-form"><label>من يوم<input name="from" type="date" required></label><label>إلى يوم<input name="to" type="date" required></label>'+
'<label>النوع<select name="reportKind"><option value="">الكل</option><option value="compensation">تعويض</option><option value="prize">جائزة</option><option value="hospitality">ضيافة</option></select></label>'+
'<button class="primary" type="submit" id="ffRewardReportRun">عرض التقرير</button><button class="outline" type="button" id="ffRewardReportCsv" disabled>تنزيل CSV</button></div></form>'+
'<p id="ffRewardReportStatus" role="status"></p><div id="ffRewardReportResult"></div>';
$('staffView')?.prepend(manager);
const service=el('div');service.id='ffRewardService';service.hidden=true;
service.innerHTML='<div class="ff-reward-form"><label>🎟️ كود خصم<input id="ffRewardServiceCode" placeholder="FF-XXXX-XXXX-XXXX-XXXX" autocomplete="off"></label><button type="button" id="ffRewardServiceApply" class="primary">🔎 عرض أصناف التعويض</button></div>';
$('newPhone')?.closest('.row')?.after(service);
const cashier=el('section');cashier.id='ffRewardCashier';cashier.hidden=true;
cashier.innerHTML='<h3>🎟️ كود خصم · تحضير كود ضيافة</h3><div class="ff-reward-form">'+
'<label>رمز الكود<input id="ffRewardCashierCode" placeholder="FF-XXXX-XXXX-XXXX-XXXX"></label>'+
'<button type="button" class="primary" id="ffRewardCashierApply">إنشاء بطاقة تحضير بالكود</button></div>';
$('cashierView')?.prepend(cashier);
const dialog=el('dialog');dialog.id='ffRewardRedeemDialog';
dialog.innerHTML='<h2>🎟️ مراجعة كود الخصم</h2><p id="ffRewardPreview"></p><div id="ffRewardPreviewItems"></div>'+
'<form id="ffRewardRedeemForm"><div class="ff-reward-form">'+
'<label>الفرع<select name="branch" required></select></label>'+
'<label id="ffRewardChannelLabel">نوع الاستلام<select name="channel">'+
'<option value="delivery">توصيل</option><option value="reservation">حجز لاستلام المطعم</option></select></label></div>'+
'<div id="ffRewardDeliveryDetails"><label>عنوان التوصيل أو المنطقة<input name="area" maxlength="300"></label>'+
'<label>أجرة التوصيل (المنتجات مجانية)<input name="fee" type="number" min="0" max="50000" step="0.01" value="0"></label></div>'+
'<label>ملاحظات (اختياري)<textarea name="notes" rows="2" maxlength="1000"></textarea></label>'+
'<label style="display:flex;align-items:start;gap:10px;font-weight:850;margin:12px 0"><input name="verify" type="checkbox" required> أؤكد مطابقة اسم العميل ورقمه للكود قبل استهلاكه</label>'+
'<p id="ffRewardRedeemStatus" role="status"></p><div class="actions">'+
'<button class="primary" id="ffRewardRedeemButton" type="submit">✅ اعتماد واستهلاك الكود مرة واحدة</button>'+
'<button type="button" id="ffRewardRedeemClose" class="outline">إلغاء</button></div></form>';
document.body.append(dialog);
const issueForm=$('ffRewardIssueForm'),redeemForm=$('ffRewardRedeemForm'),iff=k=>issueForm.elements.namedItem(k),rff=k=>redeemForm.elements.namedItem(k);
function syncRole(){
 manager.hidden=!authManager();service.hidden=!(authed()&&['manager','customer_service'].includes(role()));
 cashier.hidden=!(authed()&&role()==='cashier');
}
window.addEventListener('ff-assembly-snapshot-success',syncRole);
window.addEventListener('ff-luxe-session-reset',()=>{clearRewardReport();$('ffRewardReportForm').reset();$('ffRewardCodesList').replaceChildren();$('ffRewardResult').textContent='';catalog=[];issueQuantities.clear();chosen=null;token=null;submitBusy=false;manager.hidden=true;service.hidden=true;cashier.hidden=true;if(dialog.open)dialog.close()});
setInterval(syncRole,8000);syncRole();
async function loadCatalog(){
 if(catalog.length)return catalog;
 const result=await rpc('ff49_catalog');
 if(!Array.isArray(result))throw Error('تعذر تحميل المنيو');
 catalog=result.filter(x=>x?.kind==='item'&&x.id&&x.name);
 return catalog;
}
function renderManagerItems(){
 const list=$('ffRewardManagerItems');list.replaceChildren();
 const query=$('ffRewardItemSearch').value.trim().toLowerCase();
 const matches=catalog.filter(x=>(x.name+' '+(x.category||'')).toLowerCase().includes(query));
 for(const item of matches){
  const card=el('div');card.className='ff-reward-item';
  const add=el('button',item.name);add.type='button';add.className='outline';
  const row=el('div');row.className='ff-reward-count';
  const minus=el('button','−');minus.type='button';minus.className='outline';
  const count=el('strong');const plus=el('button','+');plus.type='button';plus.className='primary';
  const update=()=>{const q=issueQuantities.get(item.id)||0;count.textContent=q+' قطعة';plus.disabled=q>=99;minus.disabled=q<=0};
  const set=delta=>{issueQuantities.set(item.id,Math.max(0,Math.min(99,(issueQuantities.get(item.id)||0)+delta)));update()};
  add.onclick=()=>set(1);minus.onclick=()=>set(-1);plus.onclick=()=>set(1);
  row.append(minus,count,plus);card.append(add,row);list.append(card);update();
 }
}
async function managerOpen(){
 if(!authManager())return;
 try{await loadCatalog();renderManagerItems()}catch(e){$('ffRewardIssueStatus').textContent='تعذر تحميل المنيو: '+String(e.message||e)}
}
$('ffRewardItemSearch').oninput=renderManagerItems;
issueForm.addEventListener('submit',async ev=>{
 ev.preventDefault();if(!authManager()||submitBusy)return;
 const selected=catalog.filter(x=>Number(issueQuantities.get(x.id))>0).map(x=>({id:x.id,qty:issueQuantities.get(x.id)}));
 if(!selected.length){$('ffRewardIssueStatus').textContent='اختر الأصناف والكميات من المنيو';return}
 const btn=$('ffRewardIssue');btn.disabled=true;submitBusy=true;
 try{
  const res=await ffSubmitOnce('reward',{
   p_kind:iff('kind').value,p_name:iff('name').value.trim(),p_phone:iff('phone').value.trim(),
   p_items:selected,p_expiry_date:iff('expiry').value||null
  });
  if(!res?.saved)throw Error('لم يؤكد الخادم إصدار الكود');
  $('ffRewardResult').textContent='الكود: '+res.code;
  $('ffRewardIssueStatus').textContent=res.recovered&&res.status!=='issued'?'⚠️ هذا الكود صدر في المحاولة السابقة، وهو الآن مستخدم أو ملغى. لم يصدر كود جديد.'
   :(res.recovered?'✅ هذا هو الكود الصادر في المحاولة السابقة؛ لم يتكرر.':'✅ تم إصدار الكود.')+' يُستهلك مرة واحدة بأي فرع. احتفظ به لإرساله للعميل.';
  issueQuantities.clear();renderManagerItems();void managerRefresh();
 }catch(e){
  // No error code means no answer from the server: a usable code may already exist. The same button is a safe retry.
  $('ffRewardIssueStatus').textContent='⚠️ '+(e.code?String(e.message||e):'لم يصل تأكيد الإصدار؛ قد يكون الكود صادرًا. اضغط الإصدار مرة أخرى دون تغيير البيانات لاستلام الكود نفسه.');
  if(!e.code||e.code==='PT409')void managerRefresh();
 }
 finally{btn.disabled=false;submitBusy=false}
});
const rewardKinds={compensation:'تعويض',prize:'جائزة',hospitality:'ضيافة'},rewardStates={redeemed:'مستخدم',available:'متاح',expired:'منتهٍ دون استخدام',void:'ملغى'},rewardChannels={delivery:'توصيل',reservation:'حجز',cashier_pickup:'استلام من الكاشير'};
// An unused code past its expiry is refused by the server, so it is never shown as available.
const rewardState=(x,now)=>x.status==='issued'?(x.expires_at&&Date.parse(x.expires_at)<=now?'expired':'available'):x.status;
// The operating day starts at 08:00 in Sana'a (UTC+3), as in every other report.
const rewardDay=t=>new Date(Date.parse(t)-5*3600000).toISOString().slice(0,10);
const REWARD_READ=150;
// Totals of the codes issued in the period. It refuses a period older than what one reading holds instead of showing part of it.
function rewardReport(rows,{from,to,kind},now){
 const text=v=>typeof v==='string'&&v.trim().length>0,time=v=>text(v)&&Number.isFinite(Date.parse(v)),seen=new Set();
 if(!Array.isArray(rows)||rows.length>REWARD_READ||!rows.every(x=>x&&text(x.id)&&!seen.has(x.id)&&seen.add(x.id)&&text(x.code)&&rewardKinds[x.kind]&&['issued','redeemed','void'].includes(x.status)&&time(x.issued_at)&&(x.expires_at==null||time(x.expires_at))&&(x.status==='redeemed')===Boolean(x.redeemed_channel)&&(!x.redeemed_channel||rewardChannels[x.redeemed_channel])&&Array.isArray(x.items)&&x.items.length>0&&x.items.every(y=>text(y?.name)&&Number.isInteger(Number(y.qty))&&Number(y.qty)>0)))throw Error('shape');
 const oldest=rows.length===REWARD_READ?rows.map(x=>rewardDay(x.issued_at)).sort()[0]:null;
 if(oldest&&from<=oldest)return {incomplete:oldest};
 const list=rows.filter(x=>{const d=rewardDay(x.issued_at);return d>=from&&d<=to&&(!kind||x.kind===kind)}).map(x=>({day:rewardDay(x.issued_at),kind:x.kind,state:rewardState(x,now),channel:x.redeemed_channel||null,used:x.redeemed_at?rewardDay(x.redeemed_at):null,items:x.items.map(y=>({name:y.name,qty:Number(y.qty)})),customer:String(x.recipient_phone||'').replace(/[٠-٩]/g,d=>'٠١٢٣٤٥٦٧٨٩'.indexOf(d)).replace(/\D/g,'').slice(-9),name:x.recipient_name}));
 const kinds={},items=new Map(),channels={},customers=new Map();
 for(const x of list){
  const k=kinds[x.kind]??={total:0,redeemed:0,available:0,expired:0,void:0};k.total++;k[x.state]++;
  if(x.channel)channels[x.channel]=(channels[x.channel]||0)+1;
  if(x.state==='redeemed'||x.state==='available')for(const y of x.items){const n=items.get(y.name)||{redeemed:0,available:0};n[x.state]+=y.qty;items.set(y.name,n);}
  if(x.customer&&x.state!=='void'){const c=customers.get(x.customer)||{name:x.name,count:0};c.count++;customers.set(x.customer,c);}
 }
 return {list,kinds,channels,items:[...items].map(([name,n])=>({name,...n})).sort((a,b)=>b.redeemed-a.redeemed||b.available-a.available||a.name.localeCompare(b.name,'ar')),repeated:[...customers.values()].filter(c=>c.count>1).sort((a,b)=>b.count-a.count)};
}
let rewardReportData=null,rewardReportTicket=0;
function clearRewardReport(message=''){rewardReportTicket++;rewardReportData=null;$('ffRewardReportResult').replaceChildren();$('ffRewardReportCsv').disabled=true;$('ffRewardReportRun').disabled=false;$('ffRewardReportStatus').textContent=message;}
function drawRewardReport(r){
 const out=$('ffRewardReportResult'),table=(heads,rows)=>{const box=el('div'),t=el('table'),h=t.createTHead().insertRow(),b=t.createTBody();box.style.overflowX='auto';t.style.cssText='width:100%;border-collapse:collapse;margin:8px 0';for(const x of heads){const c=el('th',x);c.scope='col';c.style.cssText='text-align:start;padding:6px;border-bottom:2px solid #c62239';h.append(c);}for(const row of rows){const l=b.insertRow();for(const x of row){const c=l.insertCell();c.textContent=String(x);c.style.cssText='padding:6px;border-bottom:1px solid #ccc';}}box.append(t);return box;};
 const states=Object.keys(rewardStates),kinds=Object.entries(r.kinds);out.replaceChildren();if(!r.list.length)return;
 out.append(table(['النوع','صدر',...states.map(x=>rewardStates[x])],[...kinds.map(([k,n])=>[rewardKinds[k],n.total,...states.map(x=>n[x])]),...(kinds.length>1?[['المجموع',r.list.length,...states.map(x=>kinds.reduce((s,[,n])=>s+n[x],0))]]:[])]));
 if(r.items.length)out.append(el('h4','الأصناف المجانية'),table(['الصنف','صُرف','متاح لم يُصرف'],r.items.map(x=>[x.name,x.redeemed,x.available])));
 const channels=Object.entries(r.channels);if(channels.length)out.append(el('p','طريقة الاستلام: '+channels.map(([k,n])=>rewardChannels[k]+' '+n).join(' · ')));
 if(r.repeated.length)out.append(el('h4','عملاء لهم أكثر من كود في الفترة'),table(['العميل','عدد الأكواد'],r.repeated.map(x=>[x.name,x.count])));
}
$('ffRewardReportForm').addEventListener('input',()=>clearRewardReport());
$('ffRewardReportForm').addEventListener('submit',async ev=>{
 ev.preventDefault();if(!authManager())return;
 const f=ev.target.elements,q={from:f.namedItem('from').value,to:f.namedItem('to').value,kind:f.namedItem('reportKind').value},actor=user.id;
 if(!q.from||!q.to||q.from>q.to){clearRewardReport('تحقق من الفترة: يوم البداية قبل يوم النهاية أو يساويه.');return;}
 clearRewardReport('جارٍ قراءة الأكواد…');const ticket=rewardReportTicket,current=()=>ticket===rewardReportTicket&&authManager()&&user.id===actor;$('ffRewardReportRun').disabled=true;
 try{
  const rows=await rpc('ff_reward_list',{p_limit:REWARD_READ});if(!current())return;const r=rewardReport(rows,q,Date.now());
  if(r.incomplete){clearRewardReport('يقرأ التقرير آخر '+REWARD_READ+' كودًا فقط، وأقدمها من يوم '+r.incomplete+'. اختر بداية بعد هذا اليوم ليكون التقرير كاملًا.');return;}
  drawRewardReport(r);rewardReportData={...r,...q};$('ffRewardReportCsv').disabled=!r.list.length;$('ffRewardReportStatus').textContent=r.list.length?'الأكواد الصادرة في الفترة: '+r.list.length+'.':'لا أكواد صادرة في هذه الفترة.';
 }catch{if(current())clearRewardReport('تعذر عرض التقرير؛ لا يعني ذلك عدم وجود أكواد.');}
 finally{if(ticket===rewardReportTicket)$('ffRewardReportRun').disabled=false;}
});
// The file carries no name, phone or code: an unused code is as good as free items.
function rewardReportCsv(r){
 const cell=v=>{let x=String(v??'').replace(/[\r\n\u0000-\u001f]/g,' ');if(/^[=+\-@\t]/.test(x.trimStart()))x="'"+x;return '"'+x.replace(/"/g,'""')+'"';};
 return '\uFEFF'+[['يوم الإصدار','النوع','الحالة','يوم الاستخدام','طريقة الاستلام','الأصناف'],...r.list.map(x=>[x.day,rewardKinds[x.kind],rewardStates[x.state],x.used,rewardChannels[x.channel]||'',x.items.map(y=>y.qty+' × '+y.name).join('، ')])].map(x=>x.map(cell).join(',')).join('\r\n');
}
$('ffRewardReportCsv').onclick=()=>{
 const r=rewardReportData;if(!authManager()||!r?.list.length)return;
 const url=URL.createObjectURL(new Blob([rewardReportCsv(r)],{type:'text/csv;charset=utf-8'})),a=el('a');a.href=url;a.download='FreshFries_Rewards_'+r.from+'_'+r.to+'.csv';document.body.append(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
};
async function managerRefresh(){
 if(!authManager())return;
 const box=$('ffRewardCodesList');box.textContent='جارٍ تحميل الأكواد...';
 try{
  const rows=await rpc('ff_reward_list',{p_limit:50});
  box.replaceChildren();
  if(!rows?.length)box.textContent='لا توجد أكواد صادرة.';
  for(const x of rows){
   const line=el('article');line.style.cssText='border:1px solid #ccc;border-radius:10px;padding:10px;margin:8px 0';
   line.append(el('strong',x.code+' · '+(rewardKinds[x.kind]||x.kind)));
   line.append(el('p',x.recipient_name+' · '+x.recipient_phone+' · '+(rewardStates[rewardState(x,Date.now())]||x.status)));
   line.append(el('p',(x.items||[]).map(y=>y.qty+' × '+y.name).join('، ')));
   if(x.status==='issued'){
    const cancel=el('button','إلغاء الكود');cancel.type='button';cancel.className='outline';
    cancel.onclick=async()=>{if(!confirm('هل تلغي هذا الكود غير المستخدم؟'))return;cancel.disabled=true;
     try{await rpc('ff_reward_void',{p_code:x.code});toast('تم إلغاء الكود');void managerRefresh()}
     catch(e){await ffActionFailed('تعذر إلغاء الكود',e,managerRefresh)}finally{cancel.disabled=false}};
    line.append(cancel);
   }
   box.append(line);
  }
 }catch(e){box.textContent='تعذر جلب الأكواد: '+String(e.message||e)}
}
$('ffRewardCodesRefresh').onclick=()=>void managerRefresh();
function updateMode(){
 const mode=rff('channel').value;
 $('ffRewardDeliveryDetails').hidden=mode!=='delivery';
 rff('area').required=mode==='delivery';
}
rff('channel').onchange=updateMode;
async function beginRedeem(code,mode){
 if(!canRedeem())return;
 const input=String(code||'').trim().toUpperCase();
 if(!input)return typeof toast==='function'&&toast('أدخل كود الخصم');
 const actor=user.id;redeemMode=mode;redeemCode=input;chosen=null;token=crypto.randomUUID();
 $('ffRewardRedeemStatus').textContent='جارٍ فحص الكود...';
 if(!dialog.open)dialog.showModal();
 try{
  const x=await rpc('ff_reward_check',{p_code:input});
  if(actor!==user?.id||!canRedeem())return;
  chosen=x;
  $('ffRewardPreview').textContent=({compensation:'تعويض',prize:'جائزة',hospitality:'ضيافة'}[x.kind]||x.kind)+
   ' · العميل: '+x.customer_name+' · الهاتف: '+x.customer_phone;
  const items=$('ffRewardPreviewItems');items.replaceChildren();
  for(const item of x.items||[])items.append(el('p','🍟 '+item.qty+' × '+item.name+' · الأصناف مجانية'));
  const branch=rff('branch');branch.replaceChildren();
  for(const b of data?.branches||[])branch.add(new Option(b.name,b.id));
  rff('channel').value=mode==='cashier'?'reservation':'delivery';
  $('ffRewardChannelLabel').hidden=mode==='cashier';
  rff('channel').disabled=mode==='cashier';
  rff('verify').checked=false;rff('notes').value='';rff('area').value='';
  rff('fee').value='0';updateMode();
  $('ffRewardDeliveryDetails').hidden=mode==='cashier';
  $('ffRewardRedeemStatus').textContent='تأكد من هوية العميل. لن يُخصم الكود إلا عند حفظ الطلب بنجاح.';
 }catch(e){$('ffRewardRedeemStatus').textContent='⚠️ '+String(e.message||e)}
}
$('ffRewardServiceApply').onclick=()=>beginRedeem($('ffRewardServiceCode').value,'service');
$('ffRewardCashierApply').onclick=()=>beginRedeem($('ffRewardCashierCode').value,'cashier');
$('ffRewardRedeemClose').onclick=()=>{if(!submitBusy)dialog.close()};
redeemForm.addEventListener('submit',async e=>{
 e.preventDefault();
 if(!chosen||submitBusy||!canRedeem())return;
 if(!rff('verify').checked){$('ffRewardRedeemStatus').textContent='أكد مطابقة بيانات العميل';return}
 submitBusy=true;const button=$('ffRewardRedeemButton');button.disabled=true;
 const channel=redeemMode==='cashier'?'cashier_pickup':rff('channel').value;
 try{
  const result=await rpc('ff_reward_redeem',{
   p_code:redeemCode,p_branch:rff('branch').value,p_channel:channel,
   p_area:channel==='delivery'?rff('area').value.trim():'',
   p_fee:channel==='delivery'?Number(rff('fee').value):0,
   p_notes:rff('notes').value.trim(),p_token:token,p_identity_confirmed:true
  });
  if(!result?.saved)throw Error('لم يؤكد الخادم الاستهلاك');
  dialog.close();token=null;chosen=null;
  if(typeof toast==='function')toast('✅ تم إنشاء طلب التعويض واستُهلك الكود مرة واحدة');
  if(channel!=='delivery'&&typeof ff49OpenReservations==='function')ff49OpenReservations();
  if(typeof reload==='function')void reload(true);
  if(redeemMode==='cashier')$('ffRewardCashierCode').value='';
  else $('ffRewardServiceCode').value='';
 }catch(e){$('ffRewardRedeemStatus').textContent='⚠️ '+String(e.message||e)}
 finally{submitBusy=false;button.disabled=false}
});
const observer=new MutationObserver(()=>{if(authManager()&&!manager.hidden&&catalog.length===0)void managerOpen()});
observer.observe(document.getElementById('staffView')||document.body,{attributes:true,attributeFilter:['class','hidden'],subtree:false});
document.addEventListener('click',ev=>{if(ev.target.closest('#ffRewardManager')&&!catalog.length)void managerOpen()},true);
setInterval(()=>{if(authManager()&&!catalog.length)void managerOpen()},13000);
})();
