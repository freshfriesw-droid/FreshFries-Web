import test from 'node:test';
import assert from 'node:assert/strict';
import {createSyncHandler,readBoundedJson} from '../supabase/functions/ff360-supplier-sync-worker/handler.mjs';
const enc=new TextEncoder(),sig='a'.repeat(64),ticket='00000000-0000-4000-8000-000000000001';
const sign={kind:'menu-v1',revision:3,epoch:1796784000,signature:sig};
const req=b=>new Request('https://qa.invalid/',{method:'POST',body:JSON.stringify(b)});
const stream=(chunks)=>new ReadableStream({start(c){for(const chunk of chunks)c.enqueue(typeof chunk==='string'?enc.encode(chunk):chunk);c.close()}});
function fake({claim=true,token=sig,fetchResult=new Response('{}'),signalStatus='queued',applyResult={status:'applied',revision:3,updated_items:2},finishResult={status:'applied',revision:3,count:2},claimError=null}={}){
 const calls=[],fetches=[];
 const db=async(strings,...args)=>{const q=strings.join('?');calls.push({q,args});
  if(q.includes('ff360_menu_event_claim')){if(claimError)throw claimError;return [{claimed:claim}]}
  if(q.includes('ff360_menu_event_apply'))return [{result:applyResult}];
  if(q.includes('ff360_supplier_sync_signal'))return [{status:signalStatus}];
  if(q.includes('ff360_supplier_sync_claim'))return [{token}];
  if(q.includes('ff360_supplier_sync_finish'))return [{result:finishResult}];
  throw Error('unexpected SQL')};db.json=x=>x;
 const fetchImpl=async(url,opts)=>{fetches.push({url,opts});if(fetchResult instanceof Error)throw fetchResult;return fetchResult};
 return {handler:createSyncHandler(db,fetchImpl),calls,fetches}
}
test('bounded reader counts actual bytes across chunks and accepts split UTF-8',async()=>{const b=enc.encode('{"x":"ع"}');assert.deepEqual(await readBoundedJson(new Response(stream([b.slice(0,7),b.slice(7)])),b.length,1000),{x:'ع'});await assert.rejects(readBoundedJson(new Response(stream(['{"x":"','ع','"}'])),8,1000),/oversize/);await assert.rejects(readBoundedJson(new Response(stream([new Uint8Array([0xff])])),10,1000));});
test('declared excess, malformed JSON and stalled stream fail closed',async()=>{await assert.rejects(readBoundedJson(new Response('{}',{headers:{'content-length':'999'}}),10,1000),/oversize/);await assert.rejects(readBoundedJson(new Response('not json'),20,1000));let cancelled=false;const body=new ReadableStream({cancel(){cancelled=true}});await assert.rejects(readBoundedJson(new Response(body),10,10),/body_timeout/);assert(cancelled);});
test('oversized, malformed and multibyte request denied before DB or provider',async()=>{for(const request of [new Request('https://qa.invalid/',{method:'POST',body:'x'.repeat(513)}),new Request('https://qa.invalid/',{method:'POST',body:'{'}),new Request('https://qa.invalid/',{method:'POST',body:JSON.stringify({ticket:'ع'.repeat(300)})})]){const f=fake();assert.equal((await f.handler(request)).status,400);assert.equal(f.calls.length,0);assert.equal(f.fetches.length,0)}});
test('menu signed claim, no provider on unchanged, one apply on valid response',async()=>{let f=fake({claim:false});assert.equal((await (await f.handler(req(sign))).json()).status,'unchanged');assert.equal(f.fetches.length,0);f=fake({fetchResult:new Response('{"offers":[]}')});const r=await f.handler(req(sign));assert.equal(r.status,200);assert.equal((await r.json()).status,'applied');assert.equal(f.fetches.length,1);assert.equal(f.fetches[0].opts.redirect,'error');assert.equal(f.calls.filter(x=>x.q.includes('event_apply')).length,1);});
test('menu 401/403/429/503, oversize, invalid UTF-8 and invalid JSON never apply or retry',async()=>{for(const response of [401,403,429,503].map(status=>new Response('{}',{status})).concat([new Response('x'.repeat(200001)),new Response(stream([new Uint8Array([0xff])])),new Response('bad')])){const f=fake({fetchResult:response});assert.equal((await f.handler(req(sign))).status,503);assert.equal(f.fetches.length,1);assert.equal(f.calls.filter(x=>x.q.includes('event_apply')).length,0)}const f=fake({claimError:{code:'42501'}});assert.equal((await f.handler(req(sign))).status,401);assert.equal(f.fetches.length,0);});
test('supplier signal stays bounded and does not invoke HTTP',async()=>{const f=fake({signalStatus:'coalesced'});assert.equal((await (await f.handler(req({...sign,kind:'supplier-v1'}))).json()).status,'coalesced');assert.equal(f.fetches.length,0);assert.equal(f.calls.length,1);});
test('supplier valid ticket, single bounded response and redacted result',async()=>{const f=fake({fetchResult:new Response('{"rows":[],"employees":{}}'),finishResult:{status:'applied',revision:7,count:3,private_fixture:'omit'}});const r=await f.handler(req({ticket}));assert.equal(r.status,200);assert.deepEqual(await r.json(),{status:'applied',revision:7,count:3});assert.equal(f.fetches.length,1);assert.equal(f.calls.filter(x=>x.q.includes('sync_finish')).length,1);const denied=fake({token:null});assert.equal((await denied.handler(req({ticket}))).status,401);assert.equal(denied.fetches.length,0);});
test('supplier HTTP failures, bad JSON and oversized stream record failed once, no repeated dispatch',async()=>{for(const response of [401,403,429,503].map(status=>new Response('{}',{status})).concat([new Response('x'.repeat(2000001)),new Response('bad'),new Error('synthetic network')])){const f=fake({fetchResult:response});const r=await f.handler(req({ticket}));assert.equal(r.status,503);assert.equal(f.fetches.length,1);const finishes=f.calls.filter(x=>x.q.includes('sync_finish'));assert.equal(finishes.length,1);assert(finishes[0].q.includes('null::jsonb'));const body=await r.json();assert.equal(body.status,'sync_failed');assert(!JSON.stringify(body).includes(sig));}});

test('menu responses are projected, exact revision checked, malformed acknowledgements fail',async()=>{
 const f=fake({applyResult:{status:'applied',revision:3,updated_items:2,private_fixture:'never-return'}});
 const r=await f.handler(req(sign));assert.equal(r.status,200);assert.deepEqual(await r.json(),{status:'applied',revision:3,updated_items:2});
 const old=fake({applyResult:{status:'unchanged',revision:4,private_fixture:'omit'}});
 assert.deepEqual(await (await old.handler(req(sign))).json(),{status:'unchanged',revision:4});
 for(const applyResult of [null,{}, {status:'applied',revision:4,updated_items:2},{status:'unchanged',revision:2},{status:'applied',revision:3,updated_items:-1},{status:'private_fixture',revision:3},{status:'applied',revision:3,updated_items:'2'}]){
  const f=fake({applyResult});const r=await f.handler(req(sign));assert.equal(r.status,503);assert.deepEqual(await r.json(),{status:'menu_sync_failed',diagnostic:'unavailable'});
  assert.equal(f.calls.filter(x=>x.q.includes('event_apply')).length,1);
 }
 for(const claim of [null,0,'true',{}]){
  const f=fake({claim});assert.equal((await f.handler(req(sign))).status,503);assert.equal(f.fetches.length,0);
 }
});
test('supplier signal and completion cannot expose arbitrary values or claim success on missing result',async()=>{
 for(const signalStatus of [null,'private_fixture',{},true]){
  const f=fake({signalStatus});const r=await f.handler(req({...sign,kind:'supplier-v1'}));assert.equal(r.status,503);assert.deepEqual(await r.json(),{status:'signal_failed'});
 }
 for(const signalStatus of ['already_requested','coalesced','queued']){
  const f=fake({signalStatus});assert.deepEqual(await (await f.handler(req({...sign,kind:'supplier-v1'}))).json(),{status:signalStatus});
 }
 for(const finishResult of [null,{}, {status:'applied',revision:0,count:2},{status:'applied',revision:1,count:5001},{status:'applied',revision:1,count:'2'},{status:'private_fixture',revision:1,count:2}]){
  const f=fake({finishResult});const r=await f.handler(req({ticket}));assert.equal(r.status,503);assert.deepEqual(await r.json(),{status:'sync_failed',stage:'apply',diagnostic:'unspecified'});
  assert.equal(f.fetches.length,1);assert.equal(f.calls.filter(x=>x.q.includes('sync_finish')).length,2);
  assert(f.calls.at(-1).q.includes('null::jsonb'));
 }
 const f=fake({token:'invalid-fixture'});assert.equal((await f.handler(req({ticket}))).status,503);assert.equal(f.fetches.length,0);
});
test('rejected upstream bodies are cancelled and not read or applied',async()=>{
 for(const body of [sign,{ticket}]){
  let cancelled=false;
  const f=fake({fetchResult:new Response(new ReadableStream({cancel(){cancelled=true}}),{status:503})});
  const r=await f.handler(req(body));assert.equal(r.status,503);assert(cancelled);assert(!f.calls.some(x=>x.q.includes('event_apply')));
 }
});
