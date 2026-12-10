// Exercise the exact inline push lifecycle with synthetic browser and session boundaries.
const assert=require('node:assert/strict'),vm=require('node:vm'),fs=require('node:fs');
const html=fs.readFileSync('index.html','utf8');
const start=html.indexOf(' let ffPushWork=null,'),end=html.indexOf(" const dialog=node('dialog');",start);
assert.ok(start>0&&end>start);const source=html.slice(start,end);
function deferred(){let resolve;const promise=new Promise(r=>resolve=r);return {resolve,promise}}
function fixture({fastLogoutTimeout=false}={}){
 const calls=[],toasts=[],handlers={};const status={textContent:''};let permission='granted',prompt,configWait,subscribeWait,deviceWait;let sub;
 const makeSub=()=>({options:{applicationServerKey:Uint8Array.from([1,2,3]).buffer},toJSON:()=>({endpoint:'https://example.invalid/qa',keys:{p256dh:'synthetic',auth:'synthetic'}}),unsubscribe:async()=>{calls.push(['unsubscribe']);sub=null;return true}});
 const pushManager={getSubscription:async()=>sub,subscribe:async()=>{calls.push(['subscribe']);if(subscribeWait)await subscribeWait.promise;sub=makeSub();return sub}};
 const ctx={user:{id:'A'},data:{role:'cashier'},ff28Epoch:1,CONFIG:{url:'https://example.invalid',key:'synthetic'},btn:null,pushRoles:new Set(['cashier']),registration:Promise.resolve({pushManager}),navigator:{serviceWorker:{ready:Promise.resolve({pushManager}),addEventListener(){}}},document:{hidden:false,getElementById:id=>id==='ff-luxe-push-status'?status:null,addEventListener(){}},toast:t=>toasts.push(t),window:{isSecureContext:true,addEventListener:(n,fn)=>handlers[n]=fn},Notification:{get permission(){return permission},requestPermission:async()=>{prompt=deferred();return prompt.promise}},atob,Uint8Array,AbortController,setTimeout:(fn,ms)=>setTimeout(fn,fastLogoutTimeout&&ms===10000?0:ms),clearTimeout,console};
 ctx.window.Notification=ctx.Notification;ctx.client={auth:{getSession:async()=>({data:{session:{user:{id:ctx.user.id},access_token:'token-'+ctx.user.id}}})}};
 ctx.fetch=async(url,opt)=>{calls.push([url,opt?.headers?.Authorization,opt?.body]);let result;
 if(url.endsWith('/rest/v1/rpc/ff27_push_device')){if(deviceWait)await deviceWait.promise;result={ok:true,enabled:JSON.parse(opt.body).p_enabled}}
 else if(opt?.method==='POST')result={ok:true,sent:1};
 else{if(configWait)await configWait.promise;result={key:'AQID'}}
 return {ok:true,json:async()=>result}};
 vm.runInNewContext('(()=>{'+source+'})()',ctx);
 const reset=(id)=>{ctx.ff28Epoch++;ctx.user={id};handlers['ff-luxe-session-reset']()};
 return {ctx,calls,toasts,status,reset,get prompt(){return prompt},permission:v=>permission=v,holdConfig:()=>configWait=deferred(),holdDevice:()=>deviceWait=deferred(),holdSubscribe:()=>subscribeWait=deferred()};
}
const until=async(fn)=>{for(let i=0;i<100&&!fn();i++)await new Promise(r=>setImmediate(r));assert.ok(fn(),'fixture did not reach expected stage')};
(async()=>{
 let f=fixture();assert.equal(await f.ctx.window.ffLuxeSubscribePush(),true);assert.ok(f.calls.some(x=>x[0].includes('/rest/')&&x[1]==='Bearer token-A'));assert.ok(f.calls.some(x=>x[0].includes('/functions/')&&x[1]==='Bearer token-A'));
 await f.ctx.window.ffLuxeBeforeLogout();assert.equal(JSON.parse(f.calls.findLast(x=>x[0].includes('/rest/'))[2]).p_enabled,false);assert.ok(f.calls.some(x=>x[0]==='unsubscribe'));assert.equal(await f.ctx.window.ffLuxeSubscribePush(),false);
 f=fixture();f.permission('default');let pending=f.ctx.window.ffLuxeSubscribePush();await until(()=>f.prompt);f.reset('B');f.permission('granted');f.prompt.resolve('granted');assert.equal(await pending,false);assert.equal(f.calls.length,0);assert.equal(f.toasts.length,0);
 f=fixture();const gate=f.holdConfig();pending=f.ctx.window.ffLuxeSubscribePush();await until(()=>f.calls.length===1);f.reset('A');gate.resolve();assert.equal(await pending,false);assert.equal(f.calls.length,1);assert.equal(f.status.textContent,'');
 f=fixture();const subGate=f.holdSubscribe();pending=f.ctx.window.ffLuxeSubscribePush();await until(()=>f.calls.some(x=>x[0]==='subscribe'));f.reset('B');subGate.resolve();assert.equal(await pending,false);assert.ok(!f.calls.some(x=>x[0].includes('/rest/')));
 f=fixture();const deviceGate=f.holdDevice();pending=f.ctx.window.ffLuxeSubscribePush();await until(()=>f.calls.some(x=>x[0].includes('/rest/')));const closing=f.ctx.window.ffLuxeBeforeLogout();deviceGate.resolve();assert.equal(await pending,false);await closing;assert.equal(JSON.parse(f.calls.findLast(x=>x[0].includes('/rest/'))[2]).p_enabled,false);assert.ok(f.calls.some(x=>x[0]==='unsubscribe'));assert.ok(!f.calls.some(x=>x[0].includes('/functions/')&&x[1]));
 f=fixture({fastLogoutTimeout:true});const stalled=f.holdSubscribe();pending=f.ctx.window.ffLuxeSubscribePush();await until(()=>f.calls.some(x=>x[0]==='subscribe'));await f.ctx.window.ffLuxeBeforeLogout();f.reset('B');assert.equal(await f.ctx.window.ffLuxeSubscribePush(),false);stalled.resolve();assert.equal(await pending,false);await until(()=>f.status.textContent==='');assert.ok(!f.calls.some(x=>x[0].includes('/rest/')));
 // Browser invalidation must start even when the disable request has not settled.
 f=fixture({fastLogoutTimeout:true});assert.equal(await f.ctx.window.ffLuxeSubscribePush(),true);
 const disableGate=f.holdDevice();const closeWithDelay=f.ctx.window.ffLuxeBeforeLogout();
 await until(()=>f.calls.some(x=>x[0]==='unsubscribe'));await closeWithDelay;
 assert.ok(f.calls.some(x=>x[0]==='unsubscribe'));f.reset('B');assert.equal(await f.ctx.window.ffLuxeSubscribePush(),false);
 disableGate.resolve();
 // A pending registration must not postpone local invalidation of the captured subscription.
 f=fixture({fastLogoutTimeout:true});const activeGate=f.holdDevice();pending=f.ctx.window.ffLuxeSubscribePush();
 await until(()=>f.calls.some(x=>x[0].includes('/rest/')));const closeWhileRegistering=f.ctx.window.ffLuxeBeforeLogout();
 await until(()=>f.calls.some(x=>x[0]==='unsubscribe'));await closeWhileRegistering;f.reset('B');
 assert.equal(await f.ctx.window.ffLuxeSubscribePush(),false);activeGate.resolve();assert.equal(await pending,false);
 assert.ok(!f.calls.some(x=>x[1]==='Bearer token-B'));
 assert.match(html,/await window\.ffLuxeBeforeLogout\?\.\(\);if\(seq!==ff28Epoch\)return;const \{error\}=await client\.auth\.signOut/);
 console.log('PASS LUXE-15 session-bound push: active account, old permission, same-account reset, switched subscription, logout ordering, prompt local invalidation, no stale test');
})().catch(e=>{console.error(e);process.exitCode=1});
