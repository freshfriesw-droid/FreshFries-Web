// Bounded UTF-8 JSON reading for the existing private synchronization transport.
export async function readBoundedJson(message,maxBytes,timeoutMs){
 if(!Number.isSafeInteger(maxBytes)||maxBytes<1||!Number.isSafeInteger(timeoutMs)||timeoutMs<1)throw Error('invalid_boundary');
 const declared=message.headers.get('content-length');
 if(declared!==null&&(!/^\d+$/.test(declared)||Number(declared)>maxBytes)){void message.body?.cancel().catch(()=>{});throw Error('oversize');}
 const reader=message.body?.getReader();if(!reader)throw Error('empty_body');
 const decoder=new TextDecoder('utf-8',{fatal:true});let size=0,text='',timer;
 const deadline=new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('body_timeout')),timeoutMs)});
 try{
  for(;;){const item=await Promise.race([reader.read(),deadline]);if(item.done)break;
   size+=item.value.byteLength;if(size>maxBytes)throw Error('oversize');
   text+=decoder.decode(item.value,{stream:true});}
  text+=decoder.decode();return JSON.parse(text);
 }finally{clearTimeout(timer);void reader.cancel().catch(()=>{});}
}
const headers={"Content-Type":"application/json","Cache-Control":"no-store","X-Content-Type-Options":"nosniff"};
const reply=(body,status=200)=>new Response(JSON.stringify(body),{status,headers});
const endpoint="https://bnlwciukxfpsmdbjhclr.supabase.co/functions/v1/ff360-supplier-snapshot";
// Match the installed receiver contracts. Never expose arbitrary result fields or
// turn a missing/malformed DB result into a successful acknowledgement.
const record=v=>v!==null&&typeof v==='object'&&!Array.isArray(v);
const positive=v=>Number.isSafeInteger(v)&&v>0;
const nonnegative=v=>Number.isSafeInteger(v)&&v>=0;
const resultRow=rows=>{
 if(!Array.isArray(rows)||rows.length!==1||!record(rows[0]))throw Error('invalid_db_response');
 return rows[0];
};
const signalStates=new Set(['already_requested','coalesced','queued']);
function menuResult(v,requested){
 if(!record(v)||!positive(v.revision))throw Error('invalid_db_response');
 if(v.status==='unchanged'&&v.revision>=requested)return {status:v.status,revision:v.revision};
 if(v.status==='applied'&&v.revision===requested&&nonnegative(v.updated_items))return {status:v.status,revision:v.revision,updated_items:v.updated_items};
 throw Error('invalid_db_response');
}
function supplierResult(v){
 if(!record(v)||!['applied','unchanged'].includes(v.status)||!positive(v.revision)||!nonnegative(v.count)||v.count>5000)throw Error('invalid_db_response');
 return {status:v.status,revision:v.revision,count:v.count};
}
export function createSyncHandler(db,fetchImpl=fetch){
return async(req)=>{
  if(req.method!=="POST") return reply({status:"method_not_allowed"},405);
  let ticket="";
  try{
    const body=await readBoundedJson(req,512,5000);
    if(body?.kind==="menu-v1"){
      if(Object.keys(body).length!==4||!Number.isSafeInteger(body.revision)||body.revision<1||!Number.isSafeInteger(body.epoch)||typeof body.signature!=="string"||! /^[a-f0-9]{64}$/.test(body.signature))return reply({status:"invalid_request"},400);
      try{
        const c=await db`select ff_private.ff360_menu_event_claim(${body.revision}::bigint,${body.epoch}::bigint,${body.signature}) as claimed`;
        const claimed=resultRow(c).claimed;
        if(claimed===false)return reply({status:"unchanged"});
        if(claimed!==true)throw Error('invalid_db_response');
        const res=await fetchImpl("https://bnlwciukxfpsmdbjhclr.supabase.co/rest/v1/rpc/ff_public_menu_live",{method:"POST",headers:{"apikey":"sb_publishable_g7KPUEZVmCw9zwoG2YQp0w_bfcErTgm","Content-Type":"application/json"},body:"{}",redirect:"error",signal:AbortSignal.timeout(10000)});
        if(!res.ok){void res.body?.cancel().catch(()=>{});throw new Error("menu unavailable");}
        const payload=await readBoundedJson(res,200000,10000);
        const a=await db`select ff_private.ff360_menu_event_apply(${body.revision}::bigint,${db.json(payload)}::jsonb) as result`;
        return reply(menuResult(resultRow(a).result,body.revision));
      }catch(e){const code=e?.code;return reply({status:code==="42501"?"unauthorized":"menu_sync_failed",diagnostic:typeof code==="string"&&/^[0-9A-Z]{5}$/.test(code)?code:"unavailable"},code==="42501"?401:503);}
    }
    if(body?.kind==="supplier-v1"){
      if(Object.keys(body).length!==4||!Number.isSafeInteger(body.revision)||body.revision<1||!Number.isSafeInteger(body.epoch)||typeof body.signature!=="string"||! /^[a-f0-9]{64}$/.test(body.signature))return reply({status:"invalid_request"},400);
      try{const r=await db`select ff_private.ff360_supplier_sync_signal(${body.revision}::bigint,${body.epoch}::bigint,${body.signature}) as status`;const status=resultRow(r).status;if(!signalStates.has(status))throw Error('invalid_db_response');return reply({status});}
      catch(e){return reply({status:e?.code==="42501"?"unauthorized":"signal_failed"},e?.code==="42501"?401:503);}
    }
    if(!body||Object.keys(body).length!==1||typeof body.ticket!=="string"||! /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(body.ticket))return reply({status:"invalid_request"},400);
    ticket=body.ticket;
  }catch{return reply({status:"invalid_request"},400);}
  let claimed=false;let stage='claim';
  try{
    const row=await db`select ff_private.ff360_supplier_sync_claim(${ticket}::uuid) as token`;
    const token=resultRow(row).token;
    if(token===null)return reply({status:"unauthorized"},401);
    if(typeof token!=="string"||! /^[a-f0-9]{64}$/.test(token))throw Error('invalid_db_response');
    claimed=true;
    stage='fetch';const res=await fetchImpl(endpoint,{method:"POST",headers:{"x-ff360-read-token":token,"Content-Type":"application/json"},body:"{}",redirect:"error",signal:AbortSignal.timeout(12000)});
    if(!res.ok){void res.body?.cancel().catch(()=>{});throw new Error('source_http_'+res.status);}stage='read';
    const payload=await readBoundedJson(res,2000000,12000);
    stage='apply';const result=await db`select ff_private.ff360_supplier_sync_finish(${ticket}::uuid,${db.json(payload)}::jsonb) as result`;
    // Only non-sensitive revision, count, status leave this worker.
    const v=resultRow(result).result;
    return reply(supplierResult(v));
  }catch(e){
    const code=e?.code;const msg=e?.message;const known=['invalid supplier snapshot','supplier snapshot digest or revision invalid','stale or conflicting supplier revision','duplicate or missing supplier identity','supplier field contract invalid','supplier field invalid'];const diagnostic=typeof msg==='string'&&known.includes(msg)?msg:typeof code==='string'&&/^[0-9A-Z]{5}$/.test(code)?code:typeof msg==='string'&&/^source_http_[0-9]{3}$/.test(msg)?msg:'unspecified';
    if(claimed)try{await db`select ff_private.ff360_supplier_sync_finish(${ticket}::uuid,null::jsonb)`;}catch{/* next schedule expires ticket */}
    return reply({status:"sync_failed",stage,diagnostic},503);
  }
};
}
