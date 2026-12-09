// Deno HTTP -> production handler -> same pinned postgres adapter -> disposable PostgreSQL.
// Provider transport is synthetic; no external network, operating data, posting or schedule.
import postgres from "npm:postgres@3.4.5";
import {createSyncHandler} from "../supabase/functions/ff360-supplier-sync-worker/handler.mjs";
import assert from "node:assert/strict";
assert.equal(Deno.env.get("PGDATABASE"),"ff360_qa");
assert.equal(Deno.env.get("PGHOST"),"localhost");
assert.equal(Deno.env.get("PGUSER"),"postgres");
assert.equal(Deno.env.get("PGPASSWORD"),"ephemeral-ci-only");
const db=postgres({host:"localhost",port:5432,database:"ff360_qa",username:"postgres",password:"ephemeral-ci-only",max:4,prepare:false,connect_timeout:5,idle_timeout:10});
const endpoint="https://bnlwciukxfpsmdbjhclr.supabase.co/rest/v1/rpc/ff_public_menu_live";
let mode="ok",price=110,reads=0;
const source=async(url:string,opts:RequestInit)=>{
 assert.equal(url,endpoint);assert.equal(opts.method,"POST");assert.equal(opts.redirect,"error");
 reads++;
 if(mode==="provider_failed")return new Response("synthetic",{status:503});
 const [row]=await db`select ff_private.qa_public_menu_payload() as payload`;
 const p=row.payload;p.options.m1.price=price;
 if(mode==="malformed")delete p.options.m1.unit;
 if(mode==="stale")p.serverNow="2000-01-01T00:00:00Z";
 return Response.json(p);
};
const controller=new AbortController();
let port=0;
const listening=Promise.withResolvers<void>();
const server=Deno.serve({hostname:"127.0.0.1",port:0,signal:controller.signal,onListen(a){port=a.port;listening.resolve();}},createSyncHandler(db,source));
await listening.promise;
const url="http://127.0.0.1:"+port+"/";
async function signed(revision:number,offset=0){
 const [row]=await db`with epoch as (select floor(extract(epoch from clock_timestamp()))::bigint+${offset}::bigint as v)
 select v::int as epoch,encode(extensions.hmac('menu-v1:'||${revision}::bigint::text||':'||v::text,encode(extensions.digest('qa-event-only','sha256'),'hex'),'sha256'),'hex') as signature from epoch`;
 return {kind:"menu-v1",revision,epoch:row.epoch,signature:row.signature};
}
async function post(body:unknown){
 const r=await fetch(url,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(body),signal:AbortSignal.timeout(15000)});
 return {code:r.status,body:await r.json()};
}
async function state(){
 const [row]=await db`select e.requested_revision::int as requested,e.applied_revision::int as applied,s.snapshot_hash as fingerprint,
 (select price::int from public.ff_menu_items where id=md5('FF-MN-001')::uuid) as price,
 s.snapshot#>>'{options,m1,unit}' as unit
 from ff_private.ff360_menu_event_state e cross join ff_private.ff360_menu_sync_state s where e.singleton and s.singleton`;
 return row;
}
try {
 assert.equal((await db`select current_database() as name`)[0].name,"ff360_qa");
 const baseline=await state();assert.equal(baseline.applied,0);
 const first=await signed(1);
 assert.deepEqual(await post(first),{code:200,body:{status:"applied",revision:1,updated_items:1}});
 let applied=await state();assert.equal(applied.applied,1);assert.equal(applied.price,110);assert.equal(applied.unit,"وجبة");
 const originalReads=reads;
 assert.deepEqual(await post(first),{code:200,body:{status:"unchanged"}});assert.equal(reads,originalReads);
 const invalid=await signed(2);invalid.signature=invalid.signature[0]==="0"?"1"+invalid.signature.slice(1):"0"+invalid.signature.slice(1);
 assert.equal((await post(invalid)).code,401);
 assert.equal((await post(await signed(2,-300))).code,401);
 assert.equal(reads,originalReads);assert.deepEqual(await state(),applied);
 console.log("PASS signed HTTP -> real PostgreSQL commit, exact replay and invalid/stale authorization denial");
 const second=await signed(2);mode="provider_failed";
 assert.equal((await post(second)).code,503);
 let failed=await state();assert.equal(failed.requested,2);assert.equal(failed.applied,1);assert.equal(failed.fingerprint,applied.fingerprint);assert.equal(failed.price,110);
 mode="ok";price=120;
 assert.deepEqual(await post(second),{code:200,body:{status:"applied",revision:2,updated_items:1}});
 applied=await state();assert.equal(applied.price,120);assert.equal(applied.applied,2);
 const third=await signed(3);mode="malformed";price=130;
 assert.equal((await post(third)).code,503);
 failed=await state();assert.equal(failed.applied,2);assert.equal(failed.fingerprint,applied.fingerprint);assert.equal(failed.price,120);
 mode="ok";assert.deepEqual(await post(third),{code:200,body:{status:"applied",revision:3,updated_items:1}});
 applied=await state();assert.equal(applied.applied,3);assert.equal(applied.price,130);
 console.log("PASS upstream failure and invalid source preserve last applied revision, successful same-event recovery");
 const fourth=await signed(4);price=140;
 const concurrent=await Promise.all([post(fourth),post(fourth)]);
 assert(concurrent.every(x=>x.code===200));
 assert.equal(concurrent.filter(x=>x.body.status==="applied").length,1);
 assert.equal(concurrent.filter(x=>x.body.status==="unchanged").length,1);
 applied=await state();assert.equal(applied.applied,4);assert.equal(applied.price,140);
 const fifth=await signed(5);mode="stale";price=150;
 assert.equal((await post(fifth)).code,503);
 failed=await state();assert.equal(failed.applied,4);assert.equal(failed.fingerprint,applied.fingerprint);assert.equal(failed.price,140);
 const [gates]=await db`select (select enabled from ff_private.ff360_financial_dev_gate) as finance,(select enabled from ff_private.ff360_gl_dev_gate) as gl,(select enabled from ff_private.ff360_inventory_dev_gate) as inventory`;
 assert.deepEqual(gates,{finance:false,gl:false,inventory:false});
 console.log("PASS concurrent duplicate event commits once, stale source denied, all development gates remain closed");
} finally {
 controller.abort();
 await server.finished;
 await db.end({timeout:5});
}
