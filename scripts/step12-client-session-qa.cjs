// Execute the actual client functions, with deferred RPC/auth responses.
// No production Auth, network, tokens, or data. Node's built-in test/VM only.
'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const source=fs.readFileSync('index.html','utf8');
function extract(a,b){const x=source.indexOf(a),y=source.indexOf(b,x+a.length);assert(x>=0&&y>x,'missing source marker '+a);return source.slice(x,y);}
const reloadSource=extract('let ffSnapshotRetryAfter=0,ffSnapshotConsecutiveFailures=0;','function ding()');
const roleSource=extract('async function ff28ReadRole(','async function setSession(');
const logoutSource=extract("$('logoutBtn').onclick=","$('refreshBtn').onclick=");
const defer=()=>{let resolve,reject;const promise=new Promise((a,b)=>{resolve=a;reject=b});return {promise,resolve,reject}};
const tick=()=>new Promise(r=>setImmediate(r));
function harness(){
 const elements=new Map(),events=[],calls=[],toasts=[];
 const $=id=>{if(!elements.has(id))elements.set(id,{disabled:false,textContent:'',dataset:{},classList:{add(){},remove(){}}});return elements.get(id)};
 const c=vm.createContext({console,Date,Event:class{constructor(t){this.type=t}},window:{dispatchEvent:e=>events.push(e.type),addEventListener(){}},navigator:{onLine:true},$,data:{role:'cashier'},user:{id:'A'},ff28Epoch:1,ffV12AssemblyActive:false,client:{auth:{signOut:async()=>({error:null})}},inFlight:false,ffSnapshotRetryAfter:0,ffSnapshotConsecutiveFailures:0,selfPermissionsNextTry:0,selfPermissions:null,selfPermissionsFetchedAt:0,rejectPermissionsNextTry:0,rejectPermissions:{},rejectPermissionReady:false,additionReady:false,additionData:[],lastAdditionKey:'',fetchCount:0,ff39LastSync:Date.now(),draw(){events.push('draw')},conn(s){events.push('conn');$('connection').textContent=s},ding(){events.push('ding')},notify(){events.push('notify')},ff39RefreshInbox(){events.push('inbox')},time:()=>'',toast:s=>toasts.push(s),rpc:async(name)=>{calls.push(name);if(name==='ff49_snapshot')return {role:c.data.role};if(name==='ff38_my_permissions')return {view_reports:true};if(name==='ff52_list_additions'||name==='ff38_get_reject_permissions')return [];throw Error(name)},resetUI(){events.push('reset');c.ff28Epoch++;c.user=null;c.data=null;c.inFlight=false;c.selfPermissions=null;c.additionData=[];c.ffSnapshotStatus('locked');}});
 vm.runInContext(reloadSource+'\n'+roleSource+'\n'+logoutSource,c);
 return {c,events,calls,toasts,$};
}
function switchAccount(h,id='B'){const c=h.c;c.ff28Epoch++;c.user={id};c.data={role:'cashier',marker:'new'};c.inFlight=true;c.selfPermissions={newOnly:true};c.additionData=[{id:'new'}];c.rejectPermissions={newOnly:true};h.events.length=0;}
const submitSource=extract('const ff27Pending=new Map();',"\n\n(()=>{\n const csv=document.getElementById('ff40ExportCSV');");
function submitHarness(){
 const h=harness(),store=new Map(),sent=[];let serial=0;
 h.c.TextEncoder=TextEncoder;
 h.c.crypto={subtle:{digest:async()=>new Uint8Array([1,2,3]).buffer},randomUUID:()=>('request-'+(++serial))};
 h.c.sessionStorage={getItem:k=>store.get(k)??null,setItem:(k,v)=>store.set(k,v),removeItem:k=>store.delete(k)};
 h.c.rpc=async(n,args)=>{sent.push({n,args,actor:h.c.user?.id});return args.p_kind==='reservation'?{reservation_id:'00000000-0000-4000-8000-000000000001'}:{order_id:'00000000-0000-4000-8000-000000000001',order_number:123};};
 vm.runInContext(submitSource,h.c);
 return {...h,store,sent};
}
async function submitChecks(){
 let n=0;
 // Account changes while asynchronous hashing is in flight: no RPC or retry state.
 {const h=submitHarness(),d=defer();h.c.crypto.subtle.digest=()=>d.promise;const p=h.c.ff27Submit('delivery',{name:'old draft'});switchAccount(h);d.resolve(new Uint8Array([1]).buffer);await assert.rejects(p,/تغيرت جلسة/);assert.equal(h.sent.length,0);assert.equal(h.store.size,0);n++;}
 // Same account signs in again; generation change still blocks old draft.
 {const h=submitHarness(),d=defer();h.c.crypto.subtle.digest=()=>d.promise;const p=h.c.ff27Submit('reservation',{name:'old draft'});switchAccount(h,'A');d.resolve(new Uint8Array([1]).buffer);await assert.rejects(p,/تغيرت جلسة/);assert.equal(h.sent.length,0);n++;}
 // Identical concurrent submissions in one session share one request; another payload is refused.
 {const h=submitHarness(),d=defer();h.c.crypto.subtle.digest=()=>d.promise;const p=h.c.ff27Submit('delivery',{name:'one'});const p2=h.c.ff27Submit('delivery',{name:'one'});assert.equal(p,p2);await assert.rejects(h.c.ff27Submit('delivery',{name:'different'}),/انتظر/);d.resolve(new Uint8Array([1]).buffer);await p;assert.equal(h.sent.length,1);assert.equal(h.store.size,0);n++;}
 // Payload remains the captured draft even if the caller mutates its input during hashing.
 {const h=submitHarness(),d=defer(),input={name:'captured'};h.c.crypto.subtle.digest=()=>d.promise;const p=h.c.ff27Submit('delivery',input);input.name='changed';d.resolve(new Uint8Array([1]).buffer);await p;assert.equal(h.sent[0].args.p_input.name,'captured');n++;}
 // Network failure preserves the same retry token; success removes it.
 {const h=submitHarness();let first;h.c.rpc=async(n,args)=>{first=args.p_request;throw Error('offline')};await assert.rejects(h.c.ff27Submit('delivery',{name:'retry'}),/offline/);assert.equal(h.store.size,1);h.c.rpc=async(n,args)=>{assert.equal(args.p_request,first);return args.p_kind==='delivery_status'?{state:'not_found'}:{order_id:'00000000-0000-4000-8000-000000000001',order_number:321}};await h.c.ff27Submit('delivery',{name:'retry'});assert.equal(h.store.size,0);n++;}
 // Old response cannot display success or delete a retry token after a new generation.
 {const h=submitHarness(),d=defer();h.c.rpc=()=>d.promise;const old=h.c.ff27Submit('delivery',{name:'old'});await tick();switchAccount(h,'A');const stored=JSON.stringify({digest:'new',request:'new-request'});h.store.set('ff27-request-A-delivery',stored);d.resolve({order_number:999});await assert.rejects(old,/تغيرت جلسة/);assert.equal(h.store.get('ff27-request-A-delivery'),stored);n++;}
 assert.equal(n,6);console.log('PASS STEP12 order submit generation: '+n+' cases; stale drafts blocked, retry idempotency retained');
}
const additionSource=extract('const ff52AdditionBusy=new Set();','const ff27Pending=new Map();');
const ackSource=extract('function ff360RequireOperationalAck(','function ff360OperationalLease(');
// A server with the live contract: one receipt per actor and request, compared by content.
function additionHarness(){
 const h=harness(),store=new Map(),sent=[],saved=new Map();let serial=0,receipts=0;
 h.c.crypto={randomUUID:()=>'00000000-0000-4000-8000-'+String(++serial).padStart(12,'0')};
 h.c.sessionStorage={getItem:k=>store.get(k)??null,setItem:(k,v)=>store.set(k,v),removeItem:k=>store.delete(k)};
 const server=async(name,args)=>{
  const {request_id,items,action,...rest}=args.p_items;assert.deepEqual(Object.keys(rest),[]);assert.equal(typeof request_id,'string');assert(Array.isArray(items));
  sent.push({name,args:structuredClone(args)});const kind=name.includes('late')?'late':'regular',hash=JSON.stringify([kind,args.p_order,items]),prior=saved.get(request_id);
  if(prior&&prior.hash!==hash){if(action==='status')return {state:'conflict'};throw Error('conflict')}
  if(prior)return structuredClone(action==='status'?{state:'confirmed',result:prior.result}:prior.result);
  if(action==='status')return {state:'not_found'};
  const amount=items.reduce((n,x)=>n+x.quantity*x.unit_price,0),result={addition_id:'10000000-0000-4000-8000-'+String(++receipts).padStart(12,'0'),amount,...(kind==='late'?{state:'awaiting_driver'}:{status:'pending'})};
  saved.set(request_id,{hash,result});return structuredClone(result);
 };
 vm.runInContext(additionSource+ackSource,h.c);
 const submit=(send=server,{name='ff52_regular_addition_create',order='o1',qty=1}={})=>h.c.ff52AdditionSubmit(name,{p_order:order,p_items:[{item_name:'x',quantity:qty,unit_price:500}]},send);
 return {...h,store,sent,saved,server,submit};
}
async function additionChecks(){
 let n=0;const lost=h=>async(...a)=>{await h.server(...a);throw Error('connection lost')},never=async()=>{throw Error('connection lost')};
 // First save: one call, the exact envelope, nothing kept afterwards.
 {const h=additionHarness(),r=await h.submit();assert.equal(h.sent.length,1);assert.deepEqual(Object.keys(h.sent[0].args.p_items).sort(),['items','request_id']);assert.equal(h.store.size,0);assert.equal(r.recovered,undefined);n++;}
 // Saved but the reply was lost: the retry returns the first receipt and creates nothing.
 for(const name of ['ff52_regular_addition_create','ff52_late_addition_create']){const h=additionHarness();await assert.rejects(h.submit(lost(h),{name}),/connection lost/);assert.equal(h.store.size,1);const r=await h.submit(h.server,{name});assert.equal(h.saved.size,1);assert.equal(r.recovered,true);assert.equal(h.store.size,0);
  // The page checks the exact receipt keys, so the recovery mark must not be one of them.
  h.c.ff360RequireOperationalAck(r,{addition_id:r.addition_id,amount:500,...(name.includes('late')?{state:'awaiting_driver'}:{status:'pending'})});n++;}
 // Never reached the server: the retry reuses the identity, even with an edited draft.
 {const h=additionHarness();await assert.rejects(h.submit(never),/connection lost/);const id=[...h.store.values()][0];await h.submit(h.server,{qty:2});assert.deepEqual(h.sent.map(x=>[x.args.p_items.request_id,x.args.p_items.action]),[[id,'status'],[id,undefined]]);assert.equal(h.saved.size,1);
  // The delayed first request arrives late: the server refuses it, so only one addition exists.
  await assert.rejects(h.server('ff52_regular_addition_create',{p_order:'o1',p_items:{request_id:id,items:[{item_name:'x',quantity:1,unit_price:500}]}}),/conflict/);n++;}
 // Saved with other content: say so, send nothing, and let the next explicit attempt start fresh.
 {const h=additionHarness();await assert.rejects(h.submit(lost(h)),/connection lost/);await assert.rejects(h.submit(h.server,{qty:2}),/بمحتوى مختلف/);assert.equal(h.saved.size,1);assert.equal(h.store.size,0);await h.submit(h.server,{qty:2});assert.equal(h.saved.size,2);n++;}
 // The same applies when the order moved from a regular to a late addition in between.
 {const h=additionHarness();await assert.rejects(h.submit(lost(h)),/connection lost/);await assert.rejects(h.submit(h.server,{name:'ff52_late_addition_create'}),/بمحتوى مختلف/);assert.equal(h.saved.size,1);n++;}
 // Unknown or incomplete answers never lead to a send.
 for(const bad of [null,{},[],{state:'confirmed'},{state:'confirmed',result:{}},{state:'not_found',x:1},{state:'other'}]){const h=additionHarness();await assert.rejects(h.submit(never));const before=h.store.size;let calls=0;await assert.rejects(h.submit(async()=>{calls++;return bad}),/لم تتم إعادة الإرسال/);assert.equal(calls,1);assert.equal(h.store.size,before);n++;}
 {const h=additionHarness();await assert.rejects(h.submit(async()=>({status:'pending'})),/لم يؤكد الخادم/);assert.equal(h.store.size,1);n++;}
 // One attempt per order at a time; another order is not blocked; a damaged identity stops the send.
 {const h=additionHarness(),d=defer(),p=h.submit(()=>d.promise);await assert.rejects(h.submit(),/انتظر/);await h.submit(h.server,{order:'o2'});d.reject(Error('connection lost'));await assert.rejects(p);await h.submit();n++;}
 {const h=additionHarness();h.store.set('ff52-addition-A-o1','{broken');await assert.rejects(h.submit(),/معرف المحاولة/);assert.equal(h.sent.length,0);n++;}
 // Account change during the call: no success, and the first account keeps its identity for recovery.
 {const h=additionHarness(),d=defer(),p=h.submit(()=>d.promise);await tick();switchAccount(h);d.resolve({addition_id:'10000000-0000-4000-8000-000000000001',amount:500,status:'pending'});await assert.rejects(p,/تغيرت جلسة/);assert.equal(h.store.size,1);assert([...h.store.keys()][0].includes('-A-'));n++;}
 {const h=additionHarness();h.c.user=null;await assert.rejects(h.submit(),/تغيرت جلسة/);assert.equal(h.sent.length,0);n++;}
 // The installed page guard routes both addition calls through it, and nothing else.
 {const h=additionHarness(),guard=extract('function installRpcGuard(){','// Keep typed/manual orders available');const seen=[];h.c.currentDraft=()=>null;h.c.imported=new Map();h.c.rpc=async(name,args)=>{if(name.includes('addition_create'))return h.server(name,args);seen.push(args);return 'plain'};
  vm.runInContext(guard+';installRpcGuard();',h.c);const items=[{item_name:'x',quantity:1,unit_price:500}];
  await h.c.rpc('ff52_regular_addition_create',{p_order:'o1',p_items:items});await h.c.rpc('ff52_late_addition_create',{p_order:'o2',p_items:items});assert.equal(h.saved.size,2);
  assert.equal(await h.c.rpc('ff50_change_request',{p_items:items}),'plain');assert(Array.isArray(seen[0].p_items));n++;}
 assert.equal(n,19);console.log('PASS additions: '+n+' cases; lost replies recovered once, edited drafts, conflicts, bad answers, account change');
}
const onceSource=extract('async function ffSubmitOnce(','// Additions: one request identity');
const caseSource=extract("$('ff41Create').addEventListener(","document.addEventListener('click',async e=>{");
const rewardsFile=fs.readFileSync('scripts/luxe-one-time-rewards-20261123.js','utf8');
const rewardSource=(()=>{const a=rewardsFile.indexOf("issueForm.addEventListener('submit'"),b=rewardsFile.indexOf('async function managerRefresh',a);assert(a>0&&b>a);return rewardsFile.slice(a,b)})();
// The real complaint and reward forms against a server with the live contract: one record per actor and request.
function onceHarness(){
 const h=harness(),store=new Map(),sent=[],saved=new Map(),els={},toasts=[],loads=[];let serial=0,submit,answer=x=>x;
 const el=id=>els[id]??={value:'قيمة صالحة للاختبار',addEventListener(_,f){this.run=f}};
 const refuse=(code,message='مرفوض')=>{throw Object.assign(Error(message),{code})};
 const server=async(name,args)=>{
  assert.equal(name,'ff_submit_once');assert.deepEqual(Object.keys(args).sort(),['p_action','p_input','p_request']);sent.push(structuredClone(args));
  const key=h.c.user.id+args.p_request,hash=JSON.stringify([args.p_action,args.p_input]),prior=saved.get(key);
  if(prior){if(prior.hash!==hash)refuse('PT409');return {...prior.result,recovered:true};}
  const id='c'+(saved.size+1),result=args.p_action==='case'?{saved:true,case_id:id,status:'open'}:{saved:true,id,code:'FF-'+id,status:undefined};saved.set(key,{hash,result});return result;
 };
 Object.assign(h.c,{$:el,toast:m=>toasts.push(m),ff41LoadCases:async()=>loads.push('cases'),ff41ShowDetail:async id=>loads.push(id),
  crypto:{randomUUID:()=>'00000000-0000-4000-8000-'+String(++serial).padStart(12,'0')},
  sessionStorage:{getItem:k=>store.get(k)??null,setItem:(k,v)=>store.set(k,v),removeItem:k=>store.delete(k)},
  issueForm:{addEventListener:(_,f)=>submit=f},authManager:()=>true,submitBusy:false,catalog:[{id:'i'}],issueQuantities:new Map([['i',1]]),iff:()=>({value:'x'}),renderManagerItems(){},managerRefresh:async()=>{loads.push('codes')},
  rpc:async(...a)=>answer(await server(...a))});
 vm.runInContext(onceSource+caseSource+rewardSource,h.c);
 const actions={case:{press:()=>els.ff41Create.run(),text:()=>toasts.at(-1),edit:()=>{el('ff41Subject').value='عنوان معدل'},button:()=>els.ff41Create,list:'cases'},
  reward:{press:()=>submit({preventDefault(){}}),text:()=>els.ffRewardIssueStatus.textContent,edit:()=>h.c.issueQuantities.set('i',2),button:()=>els.ffRewardIssue,list:'codes'}};
 return {...h,store,sent,saved,els,loads,actions,refuse,server,answer:f=>{answer=f}};
}
async function onceChecks(){
 let n=0;const lose=()=>{throw Error('Failed to fetch')};
 for(const kind of ['case','reward']){
  // Saved at once: one call, nothing kept.
  {const h=onceHarness(),a=h.actions[kind];await a.press();assert.equal(h.sent.length,1);assert.equal(h.sent[0].p_action,kind);assert.equal(h.store.size,0);assert.match(a.text(),/تم (حفظ|إصدار)/);assert.equal(a.button().disabled,false);n++;}
  // Saved but the reply was lost: never "failed"; the same button returns the first record.
  {const h=onceHarness(),a=h.actions[kind];h.answer(lose);await a.press();assert.match(a.text(),/لم يصل تأكيد/);assert(h.loads.includes(a.list));assert.equal(h.store.size,1);assert(![...h.store.values()].join().includes('قيمة'));assert.equal(a.button().disabled,false);
   h.answer(x=>x.code?{...x,status:'issued'}:x);await a.press();assert.equal(h.saved.size,1);assert.equal(h.sent[0].p_request,h.sent[1].p_request);assert.match(a.text(),/لم يتكرر|ولم يتكرر/);assert.equal(h.store.size,0);n++;}
  // Never reached the server, then edited: still one record, under the same identity.
  {const h=onceHarness(),a=h.actions[kind],real=h.c.rpc;h.c.rpc=lose;await a.press();h.c.rpc=real;a.edit();await a.press();assert.equal(h.saved.size,1);assert.equal(h.sent[0].p_request,'00000000-0000-4000-8000-000000000001');assert.equal(h.store.size,0);n++;}
  // Saved, reply lost, then edited: refused with an explanation; only the next explicit press is a new record.
  {const h=onceHarness(),a=h.actions[kind];h.answer(lose);await a.press();h.answer(x=>x);a.edit();await a.press();assert.equal(h.saved.size,1);assert.match(a.text(),/بمحتوى مختلف/);assert.equal(h.store.size,0);await a.press();assert.equal(h.saved.size,2);assert.notEqual(h.sent[1].p_request,h.sent[2].p_request);n++;}
  // A refusal shows its reason and does not reload; the corrected draft is saved once.
  {const h=onceHarness(),a=h.actions[kind],real=h.c.rpc;h.c.rpc=async()=>h.refuse('42501');await a.press();assert.match(a.text(),/مرفوض/);assert.equal(h.loads.length,0);h.c.rpc=real;await a.press();assert.equal(h.saved.size,1);assert.equal(h.store.size,0);n++;}
  // An answer without a confirmed save is not success.
  {const h=onceHarness(),a=h.actions[kind];h.answer(()=>({}));await a.press();assert.match(a.text(),/لم يصل تأكيد/);assert.equal(h.store.size,1);n++;}
  // The account changed while waiting: the old answer is not shown as success and the old identity is not used by the new account.
  {const h=onceHarness(),a=h.actions[kind];h.answer(x=>{switchAccount(h);return x});await a.press();assert.doesNotMatch(a.text(),/✅|تم حفظ/);assert.equal([...h.store.keys()][0],'ff-once-'+kind+'-A');h.answer(x=>x);await a.press();assert.notEqual(h.sent[0].p_request,h.sent[1].p_request);n++;}
 }
 // A code from the earlier attempt that is no longer usable is not presented as a good code.
 {const h=onceHarness(),a=h.actions.reward;h.answer(lose);await a.press();h.answer(x=>({...x,status:'void'}));await a.press();assert.match(a.text(),/مستخدم أو ملغى/);assert.doesNotMatch(a.text(),/✅/);n++;}
 // The record of the earlier attempt is gone: its identity is dropped, so the form is not stuck.
 {const h=onceHarness();h.c.rpc=async()=>h.refuse('55000');await h.actions.case.press();assert.equal(h.store.size,0);n++;}
 assert.equal(n,16);console.log('PASS complaints and reward codes: '+n+' cases; a lost reply never creates a second record');
}
// Other saves that can be repeated: with no answer, say it may be saved, show the records and keep the text.
async function unclearSaveChecks(){
 const lost=()=>Error('Failed to fetch'),refused=()=>Object.assign(Error('مرفوض'),{code:'42501'});let n=0;
 const fakes=()=>{const els={},make=()=>{const kids={};return {value:'',dataset:{},disabled:false,textContent:'',isConnected:true,addEventListener(){},after(){},append(){},remove(){},showModal(){},close(){this.closed=true},querySelector:k=>kids[k]??=make()}};return {els,make,$:id=>els[id]??=make()}};
 for(const unclear of [true,false]){
  const fail=async()=>{throw unclear?lost():refused()};
  {const f=fakes(),toasts=[],opened=[];let click;const c=vm.createContext({$:f.$,document:{addEventListener:(_,h)=>click=h},toast:m=>toasts.push(m),ffSubmitOnce:fail,ff41LoadCases:async()=>{},ff41ShowDetail:async id=>{opened.push(id);f.els.ff41CommentBody=f.make()}});
   vm.runInContext("document.addEventListener('click',async e=>{\n const b=e.target.closest('button[data-ff41-comment]')"+extract("const b=e.target.closest('button[data-ff41-comment]')","document.addEventListener('click',async e=>{\n const b=e.target.closest('button[data-ff41-transition]')").slice("const b=e.target.closest('button[data-ff41-comment]')".length),c);
   f.$('ff41CommentBody').value='نص الرد';const b={disabled:false,dataset:{ff41Comment:'case-1'}};await click({target:{closest:()=>b}});
   assert.deepEqual(opened,unclear?['case-1']:[]);assert.equal(f.els.ff41CommentBody.value,'نص الرد');assert.match(toasts.at(-1),unclear?/قد يكون الرد محفوظًا/:/تعذر حفظ الرد: مرفوض/);assert.equal(b.disabled,false);n++;}
  {const f=fakes(),toasts=[],loads=[];const c=vm.createContext({$:f.$,toast:m=>toasts.push(m),ffSubmitOnce:fail,ff51Viewer:()=>'A',ff51SelectedPhone:'7',ff51NotesSeq:1,ff51CustomerNotes:async p=>loads.push(p)});
   vm.runInContext(extract("$('ff51CustomerNoteSave').onclick=",'function ff51DefaultArchiveDates()'),c);f.$('ff51CustomerNoteText').value='ملاحظة';await f.els.ff51CustomerNoteSave.onclick();
   assert.deepEqual(loads,unclear?['7']:[]);assert.equal(f.els.ff51CustomerNoteText.value,'ملاحظة');assert.match(toasts.at(-1),unclear?/قد تكون الملاحظة محفوظة/:/مرفوض/);assert.equal(f.els.ff51CustomerNoteSave.disabled,false);n++;}
  {const f=fakes(),box=f.make();let reads=0;const c=vm.createContext({$:f.$,document:{getElementById:()=>null,createElement:()=>box},data:{role:'manager'},user:{id:'A'},ff42Rows:[{settlement_id:'s'}],ff42Selected:0,confirm:()=>true,time:String,ffSubmitOnce:fail,rpc:async name=>{assert.equal(name,'ff_a10_fee_history');reads++;return []}});
   vm.runInContext(extract('async function ffA10FeeEvidence(r){','function ff42Recalculate(){'),c);await c.ffA10FeeEvidence({settlement_id:'s',settlement_status:'closed',cash_received:900,delivered_delivery_fees:900});
   box.querySelector('[data-fee]').value='500';box.querySelector('[data-note]').value='مرجع الإثبات';await box.querySelector('[data-save]').onclick();
   assert.equal(reads,unclear?2:1);assert.match(box.querySelector('[data-status]').textContent,unclear?/قد يكون الإثبات محفوظًا/:/مرفوض/);assert.equal(box.querySelector('[data-save]').disabled,false);n++;}
  {const f=fakes(),toasts=[],dlg=f.make();const c=vm.createContext({document:{createElement:()=>dlg,body:{append(){}}},toast:m=>toasts.push(m),ffSubmitOnce:fail});
   vm.runInContext(extract('async function grievance(orderId){','function addControls(){'),c);await c.grievance('o');dlg.querySelector('textarea').value='تفاصيل كافية للتظلم';await dlg.querySelector('[data-save]').onclick();
   assert.match(toasts.at(-1),unclear?/قد يكون التظلم محفوظًا/:/تعذر إرسال التظلم: مرفوض/);assert.equal(dlg.closed,undefined);assert.equal(dlg.querySelector('[data-save]').disabled,false);n++;}
 }
 assert.equal(n,8);console.log('PASS unclear saves: '+n+' cases; replies, customer notes, fee evidence and driver grievances');
}
// Replies, customer notes, fee evidence, driver grievances and staff messages: the real forms and the real save-once
// helper against a server with the live contract. Each entry is saved once per account and request.
const messageFile=fs.readFileSync('scripts/luxe-a11-communications.js','utf8');
const messageSource=(()=>{const a=messageFile.indexOf('send.onclick=async()=>{'),b=messageFile.indexOf('async function loadHistory(){',a);assert(a>0&&b>a);return messageFile.slice(a,b)+messageFile.match(/^function isValid\(r\)\{.*$/m)[0]})();
const keysOf={comment:['p_body','p_case'],note:['p_note','p_phone'],fee:['p_amount','p_note','p_settlement'],grievance:['p_category','p_details','p_order'],message:['p_ack','p_body','p_expected','p_people','p_priority','p_role','p_route','p_title','p_branch'].sort()};
function moreHarness(){
 const h=harness(),store=new Map(),sent=[],saved=new Map(),els={},shown=[],reads=[];let serial=0,answer=x=>x,click;
 const make=()=>{const kids={};return {value:'',dataset:{},disabled:false,textContent:'',isConnected:true,addEventListener(){},after(){},append(){},remove(){},showModal(){},close(){this.closed=true},querySelector:k=>kids[k]??=make()}};
 const el=id=>els[id]??=make(),refuse=(code,message='مرفوض')=>{throw Object.assign(Error(message),{code})};
 const server=async(name,args)=>{
  if(name==='ff_a10_fee_history'){reads.push('fee');return []}
  assert.equal(name,'ff_submit_once');sent.push(structuredClone(args));const {p_request:request,p_action:action,p_input:input}=JSON.parse(JSON.stringify(args));
  // Same shape check as the server: every key present, nothing extra.
  assert.deepEqual(Object.keys(input).sort(),keysOf[action]);if(action==='fee')assert.equal(typeof input.p_amount,'number');
  const key=h.c.user.id+request,hash=JSON.stringify([action,input]),prior=saved.get(key);
  if(prior){if(prior.hash!==hash)refuse('PT409');return {...prior.result,recovered:true};}
  const result={saved:true,id:saved.size+1,...(action==='message'?{ok:true,recipients:input.p_expected.length}:{})};saved.set(key,{hash,result});return result;
 };
 const feeBox=make(),dialog=make(),send=make();
 Object.assign(h.c,{$:el,toast:m=>shown.push(m),status:m=>shown.push(m),document:{addEventListener:(_,f)=>click=f,getElementById:()=>null,createElement:t=>t==='dialog'?dialog:feeBox,body:{append(){}}},
  crypto:{randomUUID:()=>'00000000-0000-4000-8000-'+String(++serial).padStart(12,'0')},
  sessionStorage:{getItem:k=>store.get(k)??null,setItem:(k,v)=>store.set(k,v),removeItem:k=>store.delete(k)},
  ff41LoadCases:async()=>{},ff41ShowDetail:async()=>{reads.push('comment');els.ff41CommentBody=make()},ff51Viewer:()=>h.c.user.id,ff51SelectedPhone:'7',ff51NotesSeq:1,ff51CustomerNotes:async()=>{reads.push('note')},
  data:{role:'manager'},ff42Rows:[{settlement_id:'s'}],ff42Selected:0,confirm:()=>true,time:String,
  send,actor:()=>h.c.user.id,epoch:1,live:(t,id)=>h.c.user.id===id,payload:()=>({p_role:'cashier',p_branch:null,p_priority:'information'}),composition:()=>({p_title:'عنوان',p_body:h.c.messageText,p_route:null,p_ack:false}),messageText:'نص',
  selected:()=>['u1'],sending:false,preview:null,invalidate(){h.c.preview=null},renderPreview(){},updateSelection(){},loadHistory:async()=>{reads.push('message')},
  rpc:async(...a)=>answer(await server(...a))});
 vm.runInContext(onceSource+"document.addEventListener('click',async e=>{\n "+extract("const b=e.target.closest('button[data-ff41-comment]')","document.addEventListener('click',async e=>{\n const b=e.target.closest('button[data-ff41-transition]')")
  +extract("$('ff51CustomerNoteSave').onclick=",'function ff51DefaultArchiveDates()')+extract('async function ffA10FeeEvidence(r){','function ff42Recalculate(){')+extract('async function grievance(orderId){','function addControls(){')+messageSource,h.c);
 const text=()=>shown.at(-1),b={disabled:false,dataset:{ff41Comment:'case-1'}};
 const forms={
  comment:{open(){el('ff41CommentBody').value='نص الرد'},press:(id='case-1')=>{b.dataset.ff41Comment=id;return click({target:{closest:()=>b}})},edit(){els.ff41CommentBody.value='نص معدل'},text,typed:()=>els.ff41CommentBody.value==='نص الرد'},
  note:{open(){el('ff51CustomerNoteText').value='ملاحظة'},press:()=>els.ff51CustomerNoteSave.onclick(),edit(){els.ff51CustomerNoteText.value='معدلة'},text,typed:()=>els.ff51CustomerNoteText.value==='ملاحظة'},
  fee:{async open(){await h.c.ffA10FeeEvidence({settlement_id:'s',settlement_status:'closed',cash_received:900,delivered_delivery_fees:900});feeBox.querySelector('[data-fee]').value='500';feeBox.querySelector('[data-note]').value='مرجع'},press:()=>feeBox.querySelector('[data-save]').onclick(),edit(){feeBox.querySelector('[data-fee]').value='400'},text:()=>feeBox.querySelector('[data-status]').textContent,typed:()=>feeBox.querySelector('[data-fee]').value==='500'},
  grievance:{async open(){await h.c.grievance();dialog.querySelector('select').value='other';dialog.querySelector('textarea').value='تفاصيل كافية للتظلم'},press:()=>dialog.querySelector('[data-save]').onclick(),edit(){dialog.querySelector('textarea').value='تفاصيل معدلة للتظلم'},text,typed:()=>!dialog.closed},
  message:{open(){},press:()=>{h.c.preview={key:JSON.stringify(h.c.payload()),people:[1,2]};return send.onclick()},edit(){h.c.messageText='نص معدل'},text,typed:()=>true}};
 return {...h,store,sent,saved,reads,forms,refuse,answer:f=>{answer=f}};
}
async function onceMoreChecks(){
 let n=0;const lose=()=>{throw Error('Failed to fetch')};
 for(const kind of ['comment','note','fee','grievance','message']){
  const start=async()=>{const h=moreHarness(),f=h.forms[kind];await f.open();h.reads.length=0;return {h,f}};
  // Saved at once: one call, nothing kept.
  {const {h,f}=await start();await f.press();assert.equal(h.sent.length,1);assert.equal(h.sent[0].p_action,kind);assert.equal(h.store.size,0);assert.match(f.text(),/تم (حفظ|إرسال)|حُفظت على الخادم/);n++;}
  // Saved but the reply was lost: not called a failure, the text stays, and pressing again finds the first record.
  {const {h,f}=await start();h.answer(lose);await f.press();assert.match(f.text(),/لم يصل تأكيد/);assert(f.typed());assert.equal(h.store.size,1);assert.doesNotMatch([...h.store].join(),/نص|ملاحظة|500|تفاصيل/);if(kind!=='grievance')assert(h.reads.includes(kind));
   h.answer(x=>x);await f.press();assert.equal(h.saved.size,1);assert.equal(h.sent[0].p_request,h.sent[1].p_request);assert.match(f.text(),/من المحاولة السابقة ولم (ي|ت)تكرر/);assert.equal(h.store.size,0);n++;}
  // Saved, reply lost, then edited: explained; only the next explicit press is a new record.
  {const {h,f}=await start();h.answer(lose);await f.press();h.answer(x=>x);f.edit();await f.press();assert.equal(h.saved.size,1);assert.match(f.text(),/بمحتوى مختلف/);if(kind==='comment')f.edit();await f.press();assert.equal(h.saved.size,2);assert.notEqual(h.sent[1].p_request,h.sent[2].p_request);n++;}
  // A refusal shows its reason; the corrected entry is saved once under the same identity.
  {const {h,f}=await start(),real=h.c.rpc;h.c.rpc=async(name,...a)=>name==='ff_submit_once'?h.refuse('42501'):real(name,...a);await f.press();assert.match(f.text(),/مرفوض/);assert.doesNotMatch(f.text(),/لم يصل تأكيد/);h.c.rpc=real;await f.press();assert.equal(h.saved.size,1);assert.equal(h.store.size,0);n++;}
  // The account changed while waiting: no success message, and the new account never uses the old identity.
  {const {h,f}=await start();h.answer(x=>{switchAccount(h);return x});await f.press();assert.doesNotMatch(f.text()||'',/تم (حفظ|إرسال)|حُفظت على/);assert([...h.store.keys()][0].startsWith('ff-once-'+kind+'-A'));n++;}
 }
 // A lost reply on one case does not block or change a reply on another case.
 {const h=moreHarness(),f=h.forms.comment;f.open();h.answer(lose);await f.press();h.answer(x=>x);await f.press('case-2');assert.equal(h.saved.size,2);assert.equal(h.store.size,1);assert.notEqual(h.sent[0].p_request,h.sent[1].p_request);n++;}
 // A message refused as a normal reply shows the server's reason and can be corrected.
 {const h=moreHarness(),f=h.forms.message;const real=h.c.rpc;h.c.rpc=async()=>({ok:false,saved:false,error:'تغير الجمهور؛ أعد المعاينة'});await f.press();assert.match(f.text(),/لم تُرسل الرسالة: تغير الجمهور/);h.c.rpc=real;await f.press();assert.equal(h.saved.size,1);n++;}
 // No form calls the old functions directly.
 for(const name of ['ff41_case_comment','ff51_customer_note_add','ff_a10_confirm_fee','ff_luxe_driver_grievance','ff_a11_message_send'])assert(!source.includes("rpc('"+name+"'")&&!messageFile.includes("rpc('"+name+"'"),name);n++;
 assert.equal(n,28);console.log('PASS five more save-once forms: '+n+' cases; a lost reply never creates a second record');
}
// Every kind of server answer, as the pinned client library reports it (checked against supabase-js 2.48.1).
async function answerChecks(){
 let n=0;const code=extract('async function rpc(name,args={}){','function branchName(id)'),login=extract("$('loginBtn').onclick=",'\n');
 const call=async reply=>{const c=vm.createContext({client:{rpc:async()=>reply}});vm.runInContext(code,c);try{return {value:await c.rpc('x')}}catch(e){return e}};
 assert.deepEqual(await call({data:7,error:null,status:200}),{value:7});n++;
 // Database messages and codes are unchanged.
 for(const [c,m] of [['P0001','قاعدة عمل'],['PT409','حُفظت عملية سابقة'],['42501','غير مصرح: orders']]){const e=await call({error:{code:c,message:m},status:400});assert.equal(e.message,m);assert.equal(e.code,c);n++;}
 // English database text becomes Arabic; the code stays on the error (session handling reads it) and in the text.
 for(const [c,m,want] of [['PT401','session invalid',/انتهت الجلسة/],['PGRST301','JWT expired',/انتهت الجلسة/],['23505','duplicate key value violates unique constraint "x"',/موجود من قبل/],['55P03','canceling statement due to lock timeout',/مشغول/],['XX000','internal error',/^لم يقبل الخادم العملية/],['toString','x',/^لم يقبل الخادم العملية/]]){const e=await call({error:{code:c,message:m},status:400});assert.equal(e.code,c);assert.match(e.message,want);assert.ok(e.message.endsWith('('+c+')'));assert.ok(!e.message.includes(m)||m==='x');assert.equal(e.cause.message,m);n++;}
 // No answer, or an unreadable one: unknown result, no code, no raw text.
 for(const [message,status] of [['TypeError: Failed to fetch',0],['<html><body>Bad gateway</body></html>',502],['',504],['Request timeout',408],['TypeError: Load failed',undefined]]){const e=await call({error:{message},status});assert.equal(e.code,'');assert.match(e.message,/لم يصل رد من الخادم.*راجع السجل/);assert.doesNotMatch(e.message,/[A-Za-z<]/);assert.equal(e.cause.message,message);n++;}
 // Refused before it ran: has a code, so no form says it may be saved.
 for(const [message,status,want] of [['Invalid API key',401,/قبل تنفيذه \(401\)/],['API rate limit exceeded',429,/انتظر قليلًا/]]){const e=await call({error:{message},status});assert.equal(e.code,'HTTP'+status);assert.match(e.message,want);n++;}
 // Staff account calls: a lost connection or a timeout.
 for(const name of ['TypeError','AbortError']){const c=vm.createContext({fetch:async()=>{throw Object.assign(Error('raw'),{name})}});vm.runInContext(code,c);await assert.rejects(c.ffFetch('u',{}),/^Error: لم يصل رد من الخادم/);n++;}
 {const c=vm.createContext({fetch:async(...a)=>a});vm.runInContext(code,c);assert.deepEqual([...await c.ffFetch('u',{method:'POST'})],['u',{method:'POST'}]);n++;}
 // Login.
 for(const [error,want] of [[{code:'invalid_credentials',message:'Invalid login credentials',status:400},/^فشل الدخول: بيانات الدخول غير صحيحة$/],[{name:'AuthRetryableFetchError',message:'Failed to fetch',status:0},/لم يصل رد/],[{message:'Request rate limit reached',status:429},/محاولات كثيرة/],[{message:'أدخل رقمًا صحيحًا'},/: أدخل رقمًا صحيحًا$/]]){
  const els={},$=id=>els[id]??={value:'x',textContent:''},c=vm.createContext({$,ff28Credentials:()=>({}),setSession:async()=>{throw Error('must not open')},client:{auth:{signInWithPassword:async()=>({data:{},error})}}});vm.runInContext(code+login,c);await els.loginBtn.onclick();assert.match(els.loginStatus.textContent,want);assert.equal(els.loginBtn.disabled,false);n++;}
 assert.equal(n,24);console.log('PASS server answers: '+n+' cases; lost, unreadable, refused, database rules, staff accounts, login');
}
// Action buttons: the real handlers. A lost reply never says "not done" and refreshes; a refusal is shown and does not.
async function actionTruthChecks(){
 let n=0;const rpcCode=extract('async function rpc(name,args={}){','function branchName(id)');
 const lost={message:'TypeError: Failed to fetch'},refused={code:'P0001',message:'قاعدة عمل'};
 const run=async(code,extra,error,go)=>{const log=[],els={},$=id=>els[id]??={value:'5',textContent:''};
  const c=vm.createContext({$,toast:x=>log.push('T:'+x),confirm:()=>true,prompt:()=>'سبب واضح',client:{rpc:async()=>({error,status:error===lost?0:400})},...extra(log)});
  vm.runInContext(rpcCode+code,c);await go(c,els,log);return log};
 const both=async(name,code,extra,go,mark)=>{
  const a=await run(code,extra,lost,go);assert.ok(a.some(x=>/قد تكون العملية تمت/.test(x)),name+' lost '+a);assert.ok(!a.some(x=>/تعذر|لم تُنفذ/.test(x)),name+' false failure '+a);assert.ok(a.includes(mark),name+' no refresh '+a);n++;
  const b=await run(code,extra,refused,go);assert.ok(b.some(x=>/: قاعدة عمل$/.test(x)),name+' refusal '+b);assert.ok(!b.includes(mark),name+' refreshed '+b);n++;};
 const reload=log=>({reload:async()=>log.push('R')});
 await both('clock',extract("$('clockInBtn').onclick=",'\n'),reload,(c,e)=>e.clockInBtn.onclick(),'R');
 const settle=log=>({ff42Rows:[{driver_id:'d',branch_id:'b',settlement_id:'s'}],ff42Selected:0,ff42Load:async()=>log.push('R'),ff42Pick:async()=>{}});
 await both('settlement save',extract('async function ff42Save(){','async function ff42Close(){'),settle,c=>c.ff42Save(),'R');
 await both('settlement close',extract('async function ff42Close(){','async function ff42ShowDetail(){'),settle,c=>c.ff42Close(),'R');
 const press=dataset=>async c=>{const b={dataset,disabled:false,isConnected:true};await c.h({target:{closest:()=>b},stopImmediatePropagation(){},preventDefault(){}});assert.equal(b.disabled,false);};
 const wrap=code=>'let __h;const document={addEventListener:(_,f)=>{__h=f}};var h=(...a)=>__h(...a);'+code;
 await both('transfer',wrap(extract("document.addEventListener('click',async e=>{\n const b=e.target.closest('button[data-ff49-confirm-transfer]",'// Manual assignment now')),log=>({...reload(log),ff49LoadTransfers:async()=>log.push('L')}),press({ff49Receive:'o'}),'R');
 await both('order change',wrap(extract("document.addEventListener('click',async e=>{\n const b=e.target.closest('[data-ff50-change]",'</script>')),log=>({...reload(log),ff50Refresh:async()=>log.push('L')}),press({ff50Service:'o'}),'R');
 await both('handover',wrap(extract("document.addEventListener('click',async e=>{\n const b=e.target.closest('button[data-cashier][data-stage=\"handed_over\"]","},true);")+'},true);'),log=>({...reload(log),data:{role:'cashier'},ff360OperationalContext:()=>()=>true,ff360OperationalLease:()=>()=>{}}),press({cashier:'o'}),'R');
 // The order-cycle panel: its own error line, after its own refresh.
 const cycle="var rows=[{id:'o'}],healthy=true,busy=false,expanded='',invoiceDrafts=new Map(),reofferDrafts=new Map();"+extract('async function doAction(type,id){',"const launch=document.createElement('button');launch.id='ff60-launch'");
 await both('order cycle',cycle,log=>({err:x=>{if(x)log.push('T:'+x)},render(){},hasIssues:()=>false,refresh:async()=>log.push('R')}),c=>c.doAction('receive','o'),'R');
 // Cancelling a reward code used to show nothing at all when it failed.
 const rewards=fs.readFileSync('scripts/luxe-one-time-rewards-20261123.js','utf8'),at=rewards.indexOf('cancel.onclick=async()=>{');assert.ok(at>0);
 await both('reward cancel','var cancel={};const x={code:"c"};'+rewards.slice(at,rewards.indexOf('line.append(cancel)',at)),log=>({managerRefresh:async()=>log.push('R')}),async c=>{await c.cancel.onclick();assert.equal(c.cancel.disabled,false)},'R');
 assert.equal(n,16);console.log('PASS action buttons: '+n+' cases; a lost reply is never shown as not done, and the screen refreshes');
}
async function main(){
 let count=0;
 // Successful normal refresh, followed by a stale permissions response.
 {const h=harness();await h.c.reload(true);assert(h.events.includes('draw'));assert.equal(h.c.inFlight,false);count++;}
 {const h=harness(),d=defer();h.c.rpc=async n=>{h.calls.push(n);return n==='ff49_snapshot'?{role:'cashier'}:n==='ff38_my_permissions'?d.promise:[]};const p=h.c.reload(true);await tick();switchAccount(h);d.resolve({oldOnly:true});await p;assert.equal(h.c.selfPermissions.newOnly,true);assert.equal(h.c.additionData[0].id,'new');assert.equal(h.c.inFlight,true);assert(!h.calls.includes('ff52_list_additions'));assert(!h.events.includes('draw'));count++;}
 // Same user, different session epoch: stale additions must not repopulate caches.
 {const h=harness(),d=defer();h.c.rpc=async n=>n==='ff49_snapshot'?{role:'cashier'}:n==='ff38_my_permissions'?{}:d.promise;const p=h.c.reload(true);await tick();switchAccount(h,'A');d.resolve([{id:'old',status:'pending'}]);await p;assert.equal(h.c.additionData[0].id,'new');assert.equal(h.c.inFlight,true);assert(!h.events.includes('draw'));count++;}
 // A late failing RPC from old session must not reset or alter the new session.
 {const h=harness(),d=defer();h.c.rpc=async n=>n==='ff49_snapshot'?d.promise:[];const p=h.c.reload(true);switchAccount(h);d.reject(Object.assign(Error('old denied'),{code:'42501'}));await p;assert.equal(h.c.user.id,'B');assert.equal(h.c.inFlight,true);assert(!h.events.includes('reset'));count++;}
 // PostgREST session invalidation from snapshot and a nested permission call.
 for(const at of ['ff49_snapshot','ff38_my_permissions']){const h=harness();h.c.rpc=async n=>{if(n===at)throw Object.assign(Error('session invalid'),{code:'PT401'});return {role:'cashier'}};await h.c.reload(true);assert(h.events.includes('reset'));assert.equal(h.c.user,null);count++;}
 // Role resolution is request-local and abandons stale fallback.
 {const h=harness();h.c.rpc=async()=>({role:'manager',marker:'onlyA'});const x=await h.c.ff28ReadRole(1);assert.equal(x.role,'manager');assert.equal(x.snapshot.marker,'onlyA');count++;}
 {const h=harness(),d=defer();h.c.rpc=async n=>{h.calls.push(n);return d.promise};const p=h.c.ff28ReadRole(1);switchAccount(h);d.reject(Error('stale'));assert.equal(await p,null);assert.equal(h.calls.length,1);count++;}
 {const h=harness();h.c.rpc=async n=>{if(n==='ff49_snapshot')throw Object.assign(Error('session invalid'),{code:'PT401'});throw Error('must not fall back')};await assert.rejects(h.c.ff28ReadRole(1),/session invalid/);count++;}
 // Logout must handle the returned Supabase error, retain driver clock-out protection,
 // and never reset another session after an awaited operation.
 {const h=harness();h.c.client.auth.signOut=async()=>({error:Error('offline')});await h.$('logoutBtn').onclick();assert(!h.events.includes('reset'));assert(h.toasts[0].includes('لم يتم تأكيد'));assert.equal(h.$('logoutBtn').disabled,false);count++;}
 {const h=harness();let scope;h.c.client.auth.signOut=async x=>{scope=x.scope;return {error:null}};await h.$('logoutBtn').onclick();assert.equal(scope,'local');assert(h.events.includes('reset'));count++;}
 {const h=harness();h.c.data.role='driver';h.c.rpc=async()=>{throw Error('pending assignment')};let calls=0;h.c.client.auth.signOut=async()=>{calls++;return {error:null}};await h.$('logoutBtn').onclick();assert.equal(calls,0);assert(!h.events.includes('reset'));count++;}
 {const h=harness(),d=defer();h.c.data.role='driver';h.c.rpc=async()=>d.promise;let calls=0;h.c.client.auth.signOut=async()=>{calls++;return {error:null}};const p=h.$('logoutBtn').onclick();switchAccount(h);d.resolve({ok:true});await p;assert.equal(calls,0);assert(!h.events.includes('reset'));count++;}
 {const h=harness(),d=defer();h.c.client.auth.signOut=async()=>d.promise;const p=h.$('logoutBtn').onclick();switchAccount(h);d.resolve({error:null});await p;assert.equal(h.c.user.id,'B');assert(!h.events.includes('reset'));count++;}
 assert.equal(count,14);console.log('PASS STEP12 client session generation: '+count+' cases; deferred RPC isolation, revoked session, role fallback, logout');
}
async function connectionChecks(){
 let n=0;
 // No false success on offline; keep last confirmed snapshot time and make no request.
 {const h=harness();await h.c.reload(true);const at=h.$('connection').dataset.lastConfirmedAt;assert(at);assert.equal(h.$('connection').dataset.syncState,'confirmed');const before=h.calls.length;h.c.navigator.onLine=false;await h.c.ffSnapshotNetworkChanged();await h.c.reload(true);assert.equal(h.calls.length,before);assert.equal(h.$('connection').dataset.syncState,'offline');assert.equal(h.$('connection').dataset.lastConfirmedAt,at);n++;}
 // Reconnect reads exactly once even with a previous retry backoff, without writing.
 {const h=harness();h.c.navigator.onLine=false;await h.c.ffSnapshotNetworkChanged();h.c.navigator.onLine=true;await h.c.ffSnapshotNetworkChanged();assert.equal(h.calls.filter(x=>x==='ff49_snapshot').length,1);assert(h.calls.every(x=>['ff49_snapshot','ff38_my_permissions','ff52_list_additions','ff38_get_reject_permissions'].includes(x)));assert.equal(h.$('connection').dataset.syncState,'confirmed');n++;}
 // A failed refresh is stale, never a newer confirmed timestamp.
 {const h=harness();await h.c.reload(true);const at=h.$('connection').dataset.lastConfirmedAt;h.c.rpc=async()=>{throw Error('network timeout')};await h.c.reload(true);assert.equal(h.$('connection').dataset.syncState,'failed');assert.equal(h.$('connection').dataset.lastConfirmedAt,at);n++;}
 // A pre-disconnect response cannot update after reconnect; release only its own
 // in-flight slot, then re-read once and confirm the new response.
 {const h=harness(),old=defer(),fresh=defer();let calls=0;h.c.rpc=async name=>{if(name==='ff49_snapshot')return ++calls===1?old.promise:fresh.promise;return name==='ff38_my_permissions'?{}:[]};const p=h.c.reload(true);h.c.navigator.onLine=false;await h.c.ffSnapshotNetworkChanged();h.c.navigator.onLine=true;await h.c.ffSnapshotNetworkChanged();assert.equal(calls,1);old.resolve({role:'cashier',marker:'old'});await p;await tick();assert.equal(calls,2);assert.equal(h.$('connection').dataset.syncState,'recovering');assert.notEqual(h.c.data.marker,'old');fresh.resolve({role:'cashier',marker:'new'});await tick();assert.equal(h.c.data.marker,'new');assert.equal(h.$('connection').dataset.syncState,'confirmed');n++;}
 // Sign-out clears timestamp, and a late response cannot revive old status.
 {const h=harness();await h.c.reload(true);const d=defer();h.c.rpc=async()=>d.promise;const p=h.c.reload(true);h.c.resetUI();d.resolve({role:'cashier'});await p;assert.equal(h.$('connection').dataset.syncState,'locked');assert.equal(h.$('connection').dataset.lastConfirmedAt,'');n++;}
 assert.equal(n,5);console.log('PASS D129 staff snapshot recovery: '+n+' cases; offline no reads, no automatic mutation replay, fresh generation only');
}
async function outcomeChecks(){
 const result={order_id:'00000000-0000-4000-8000-000000000001',order_number:321};
 const slot='ff27-request-A-delivery';
 const seed=h=>h.store.set(slot,JSON.stringify({digest:'010203',request:'request-old'}));
 let n=0;
 // Confirmed previous receipt: no second submission.
 {const h=submitHarness();seed(h);h.c.rpc=async(n,args)=>{h.sent.push(args);return {state:'confirmed',result}};const r=await h.c.ff27Submit('delivery',{name:'same'});assert.equal(r.order_number,321);assert.equal(h.sent.length,1);assert.equal(h.sent[0].p_kind,'delivery_status');assert(!h.store.has(slot));n++;}
 // Edited content after uncertain response uses the same request ID even when absent.
 {const h=submitHarness();seed(h);h.c.crypto.subtle.digest=async()=>new Uint8Array([9]).buffer;h.c.rpc=async(n,args)=>{h.sent.push(args);return args.p_kind==='delivery_status'?{state:'not_found'}:result};await h.c.ff27Submit('delivery',{name:'edited'});assert.equal(h.sent.length,2);assert(h.sent.every(x=>x.p_request==='request-old'));assert.equal(h.sent[1].p_input.name,'edited');assert(!h.store.has(slot));n++;}
 // A confirmed conflicting prior payload is not presented as success or resent.
 {const h=submitHarness();seed(h);h.c.rpc=async(n,args)=>{h.sent.push(args);return {state:'conflict'}};await assert.rejects(h.c.ff27Submit('delivery',{name:'different'}),/محتوى مختلف/);assert.equal(h.sent.length,1);assert(!h.store.has(slot));n++;}
 // Read failure or malformed response cannot trigger a mutation or clear the token.
 for(const reply of [()=>{throw Error('status unavailable')},()=>({state:'confirmed',result:{order_number:321}}),()=>({state:'not_found',unexpected:true})]){const h=submitHarness();seed(h);const previous=h.store.get(slot);h.c.rpc=async(n,args)=>{h.sent.push(args);return reply()};await assert.rejects(h.c.ff27Submit('delivery',{name:'same'}));assert.equal(h.sent.length,1);assert.equal(h.store.get(slot),previous);n++;}
 // Offline click never creates a token or submits.
 {const h=submitHarness();h.c.navigator.onLine=false;await assert.rejects(h.c.ff27Submit('delivery',{name:'same'}),/انقطع الاتصال/);assert.equal(h.sent.length,0);assert.equal(h.store.size,0);n++;}
 // A disconnect/reconnect during status check cannot turn an old click into a write.
 {const h=submitHarness(),d=defer();seed(h);const previous=h.store.get(slot);h.c.rpc=async(n,args)=>{if(n==='ff27_submit'){h.sent.push(args);return d.promise}return n==='ff49_snapshot'?{role:'cashier'}:n==='ff38_my_permissions'?{}:[]};const work=h.c.ff27Submit('delivery',{name:'same'});await tick();h.c.navigator.onLine=false;await h.c.ffSnapshotNetworkChanged();h.c.navigator.onLine=true;await h.c.ffSnapshotNetworkChanged();d.resolve({state:'not_found'});await assert.rejects(work,/انقطع الاتصال/);assert.equal(h.sent.length,1);assert.equal(h.store.get(slot),previous);n++;}
 // Bad direct submit result is uncertain and retains its token.
 {const h=submitHarness();h.c.rpc=async()=>({order_number:321});await assert.rejects(h.c.ff27Submit('delivery',{name:'same'}),/لم يتم التحقق/);assert(h.store.has(slot));n++;}
 // Reservation status uses its own kind and confirms without replay.
 {const h=submitHarness();const key='ff27-request-A-reservation';h.store.set(key,JSON.stringify({digest:'010203',request:'request-res'}));h.c.rpc=async(n,args)=>{h.sent.push(args);return {state:'confirmed',result:{reservation_id:'00000000-0000-4000-8000-000000000001'}}};await h.c.ff27Submit('reservation',{name:'same'});assert.equal(h.sent.length,1);assert.equal(h.sent[0].p_kind,'reservation_status');assert(!h.store.has(key));n++;}
 assert.equal(n,10);console.log('PASS D129 atomic outcome before retry: '+n+' cases; read before resend, same identity, no false success');
}
main().then(submitChecks).then(connectionChecks).then(outcomeChecks).then(additionChecks).then(onceChecks).then(unclearSaveChecks).then(onceMoreChecks).then(answerChecks).then(actionTruthChecks).catch(e=>{console.error(e);process.exitCode=1});
