// A05: exercise the actual checked-in employee Edge handler offline.
// Auth/DB/CAPTCHA adapters are synthetic. No network, real accounts or DB writes.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import {stripTypeScriptTypes} from 'node:module';
import {webcrypto,createHash} from 'node:crypto';
const raw=fs.readFileSync('supabase/functions/ff61-employees/index.ts','utf8');
const imports=/^import \{ (serve|createClient) \} from "[^"\r\n]+";\r?$/gm;
assert.equal([...raw.matchAll(imports)].length,2,'unexpected adapter imports');
const source=raw.replace(imports,'');
const actor='11111111-1111-4111-8111-111111111111',app='22222222-2222-4222-8222-222222222222',newUser='33333333-3333-4333-8333-333333333333',branch='44444444-4444-4444-8444-444444444444';
const origin='https://qa.invalid',validToken='qa-valid-token-abcdefghijklmnopqrstuvwxyz';
const otherUser='55555555-5555-4555-8555-555555555555',fixtureIp='192.0.2.10',fixtureEmail='applicant@qa.invalid';
const env={SUPABASE_URL:origin,SUPABASE_SERVICE_ROLE_KEY:'fixture-admin',SUPABASE_ANON_KEY:'fixture-public',FF61_ALLOWED_ORIGINS:origin,FF62_TURNSTILE_SECRET:'fixture-captcha',FF62_RATE_SALT:'fixture-rate'};
let handler,mode='ok',cap=true,sessionValid=true,deniedRateKey=null,created=0,deleted=0,trackingReads=0,record=null;
const inserts=[],calls=[],captchaCalls=[],unexpected=[];
const plain=x=>JSON.parse(JSON.stringify(x));
const failAdapter=name=>{unexpected.push(name);throw Error('Unexpected adapter call')};
const project=columns=>Object.fromEntries(columns.split(',').map(k=>[k,record[k]??null]));
function resetApprovalCase(){
 record.status='pending';record.approved_user_id=null;record.approved_role=null;record.decision_reason=null;
}
const mock={
 auth:{getUser:async token=>({data:{user:token===validToken?{id:actor}:null}}),
 admin:{createUser:async()=>{created++;return {data:{user:{id:newUser}}}},deleteUser:async uid=>{assert.equal(uid,newUser);deleted++;return {error:null}}}},
 rpc:async(name,args)=>{
  calls.push({name,args:plain(args)});
  if(name==='ff62_claim_public_request')return {data:args.p_key!==deniedRateKey};
  if(name==='ff61_can_act')return {data:cap};
  if(name==='ff_a05_approve_application'){
   if(mode==='ok'||mode==='committed'||mode==='other'){
    record.status='approved';record.approved_user_id=mode==='other'?otherUser:newUser;
    record.approved_role=args.p_role;record.decision_reason=args.p_reason;
   }
   return mode==='ok'?{data:{approved:true,desk:args.p_desk}}:{error:{message:'QA uncertainty'}};
  }
  if(name==='ff61_reject_application')return {data:{rejected:true}};
  return failAdapter(name);
 },
 from:table=>{
  if(table!=='ff61_employee_applications')return failAdapter(table);
  return {
   insert:async row=>{
    inserts.push(plain(row));
    record={id:app,status:'pending',approved_user_id:null,approved_role:null,decision_reason:null,...plain(row)};
    return {error:null};
   },
   select:columns=>({eq:(field,value)=>({
    single:async()=>({data:field==='id'&&value===app&&record?project(columns):null}),
    maybeSingle:async()=>{
     if(field==='tracking_token_hash'){trackingReads++;return {data:record&&record.tracking_token_hash===value?project(columns):null};}
     if(field==='id'&&value===app){
      if(mode==='unknown')return {error:{message:'QA offline'},data:null};
      return {data:record?project(columns):null};
     }
     return failAdapter('query scope');
    }
   })})
  };
 }
};
const sandbox={
 serve:fn=>{assert.equal(handler,undefined);handler=fn;},
 createClient:(_url,key)=>key===env.SUPABASE_SERVICE_ROLE_KEY?mock:key===env.SUPABASE_ANON_KEY?{
  rpc:async name=>name==='ff_step12_session_valid'?{data:sessionValid}:failAdapter(name)
 }:failAdapter('client'),
 Deno:{env:{get:key=>env[key]}},TextEncoder,crypto:webcrypto,URLSearchParams,Request,Response,AbortSignal,console,
 fetch:async(url,options)=>{
  if(url!=='https://challenges.cloudflare.com/turnstile/v0/siteverify'||options.method!=='POST'||options.body.get('secret')!==env.FF62_TURNSTILE_SECRET)return failAdapter('network');
  const response=options.body.get('response');captchaCalls.push(response);
  return new Response(JSON.stringify({success:response==='fixture-token'}),{status:200});
 }
};
vm.runInNewContext(stripTypeScriptTypes(source,{mode:'strip'}),sandbox,{filename:'actual-edge-handler.js'});
assert.equal(typeof handler,'function');
async function send(body,authenticated=false,where=origin,ip=''){
 const headers={'origin':where,'content-type':'application/json'};if(authenticated)headers.authorization='Bearer '+validToken;
 if(ip)headers['cf-connecting-ip']=ip;
 const res=await handler(new Request(origin+'/functions/v1/ff61-employees',{method:'POST',headers,body:JSON.stringify(body)}));
 assert.deepEqual(unexpected,[]);
 return {status:res.status,data:await res.json()};
}
const application={full_name:'اسم  تجريبي',phone:'700000001',qualification:'QA',address:'QA address',age_years:25,marital_status:'single',requested_role:'cashier',privacy_agreement:true};
const submit=(overrides={},captcha_token='fixture-token',where=origin,ip='')=>send({action:'submit',application:{...application,...overrides},captcha_token},false,where,ip);
const rateKey=(kind,value)=>createHash('sha256').update(env.FF62_RATE_SALT+'|'+kind+'|'+value).digest('hex');
const rateContract=(kind,value,p_limit,p_minutes)=>({p_key:rateKey(kind,value),p_limit,p_minutes});
const submitRates=[rateContract('submit:ip',fixtureIp,12,60),rateContract('submit:global','all',500,1440),rateContract('submit:phone','+967700000001',3,1440),rateContract('submit:email',fixtureEmail,3,1440)];
const rateCalls=since=>calls.slice(since).filter(x=>x.name==='ff62_claim_public_request').map(x=>x.args);
// Public submission: validate both names and consent before any protected adapter.
for(const full_name of ['اختبار','   ',' اختبار   ']){
 const before=calls.length;
 const r=await submit({full_name});assert.equal(r.status,400);
 assert.match(r.data.error,/الاسم|اسمك/);assert.equal(calls.length,before);
 assert.equal(captchaCalls.length,0);assert.equal(inserts.length,0);assert.equal(created,0);
}
assert.equal((await submit({privacy_agreement:false})).status,400);
assert.equal((await submit({},'')).status,400);
assert.equal((await submit({},'bad-token')).status,400);
assert.equal((await submit({},'fixture-token','https://other.invalid')).status,403);
// Both official addresses pass the address check whatever the setting holds: the request reaches the consent check.
for(const site of ['https://freshfriesz.com','https://delivery.freshfriesz.com'])assert.equal((await submit({privacy_agreement:false},'fixture-token',site)).status,400);
for(const site of ['http://freshfriesz.com','https://freshfriesz.com.other.invalid','https://menu.freshfriesz.com','null'])assert.equal((await submit({privacy_agreement:false},'fixture-token',site)).status,403);
assert.equal(inserts.length,0);assert.equal(created,0);
for(const [i,contract] of submitRates.entries()){
 const before=calls.length;deniedRateKey=contract.p_key;
 try{assert.equal((await submit({email:fixtureEmail},'fixture-token',origin,fixtureIp)).status,429);}
 finally{deniedRateKey=null;}
 assert.deepEqual(rateCalls(before),submitRates.slice(0,i+1));
 assert.equal(inserts.length,0);assert.equal(created,0);
}
const beforeSubmit=calls.length;
let r=await submit({email:fixtureEmail},'fixture-token',origin,fixtureIp);assert.equal(r.status,201);
assert.deepEqual(rateCalls(beforeSubmit),submitRates);assert.match(r.data.application_id,/^[a-f0-9]{64}$/);
const receipt=r.data.application_id;
assert.equal(inserts.length,1);assert.equal(created,0);assert.equal(inserts[0].full_name,'اسم تجريبي');
assert.equal(inserts[0].tracking_token_hash,createHash('sha256').update(receipt).digest('hex'));
assert.equal(JSON.stringify(inserts).includes(receipt),false);
assert.equal(calls.filter(x=>x.name==='ff_a05_approve_application').length,0);
const statusRate=rateContract('status:ip',fixtureIp,30,60),beforeStatus=calls.length,beforeReads=trackingReads;
deniedRateKey=statusRate.p_key;
try{assert.equal((await send({action:'status',application_id:receipt},false,origin,fixtureIp)).status,429);}
finally{deniedRateKey=null;}
assert.deepEqual(rateCalls(beforeStatus),[statusRate]);assert.equal(trackingReads,beforeReads);
const beforeAllowedStatus=calls.length;
r=await send({action:'status',application_id:receipt},false,origin,fixtureIp);
assert.deepEqual(rateCalls(beforeAllowedStatus),[statusRate]);assert.equal(trackingReads,beforeReads+1);
assert.equal(r.status,200);assert.equal(r.data.status,'pending');
assert.deepEqual(Object.keys(r.data).sort(),['approved_role','decided_at','decision_reason','ok','status','submitted_at'].sort());
assert.equal((await send({action:'status',application_id:'f'.repeat(64)})).status,404);
assert.equal((await send({action:'status',application_id:'invalid'})).status,400);
assert.equal(created,0);
console.log('PASS A05 public submission and restricted tracking: name, consent, CAPTCHA, origin, rate, hashed receipt, pending status and no premature account creation');
// Existing approval contract plus explicit role/branch/password/phone denials.
const approval={action:'approve',application_id:app,role:'cashier',branch_id:branch,desk:'cairo_first',reason:'QA reviewed identity',password:'Qa!23456',phone_ownership_verified:true};
r=await send(approval);assert.equal(r.status,401);
sessionValid=false;r=await send(approval,true);assert.equal(r.status,401);assert.equal(created,0);sessionValid=true;
cap=false;r=await send(approval,true);assert.equal(r.status,400);assert.equal(created,0);cap=true;
for(const override of [{role:'unknown'},{branch_id:''},{password:'a'.repeat(7)},{phone_ownership_verified:false}]){
 r=await send({...approval,...override},true);assert.equal(r.status,400);assert.equal(created,0);
}
assert.equal(calls.filter(x=>x.name==='ff_a05_approve_application').length,0);
r=await send(approval,true);assert.equal(r.status,200);assert.equal(r.data.desk,'cairo_first');assert.equal(created,1);assert.ok(!JSON.stringify(r.data).includes(approval.password));
const call=calls.find(x=>x.name==='ff_a05_approve_application');
for(const [k,v] of Object.entries({p_application:app,p_actor:actor,p_auth_user:newUser,p_role:approval.role,p_branch:branch,p_desk:approval.desk,p_reason:approval.reason}))assert.equal(call.args[k],v);
assert.ok(!JSON.stringify(call.args).includes(approval.password));
r=await send({action:'status',application_id:receipt});assert.equal(r.data.status,'approved');assert.equal(r.data.approved_role,'cashier');
r=await send(approval,true);assert.equal(r.status,409);assert.equal(created,1);
console.log('PASS A05 approval: current session, capability, explicit input checks, exact existing role/branch/desk binding, approved tracking and no duplicate approval');
// Preserve the original separate acknowledgement-loss/cleanup regression cases.
resetApprovalCase();mode='unknown';r=await send(approval,true);assert.equal(r.status,409);assert.equal(deleted,0,'ambiguous committed decision must not delete user');
resetApprovalCase();mode='committed';r=await send(approval,true);assert.equal(r.status,200);assert.equal(deleted,0);
resetApprovalCase();mode='failure';r=await send(approval,true);assert.equal(r.status,409);assert.equal(deleted,1);
resetApprovalCase();mode='other';r=await send(approval,true);assert.equal(r.status,409);assert.equal(deleted,2);
assert.equal(record.status,'approved');assert.equal(record.approved_user_id,otherUser);assert.ok(!r.data.ok);
console.log('PASS A05 acknowledgement loss: uncertain decision, committed readback, known failure cleanup, exact account readback; all cases isolated');
