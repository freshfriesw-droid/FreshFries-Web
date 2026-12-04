import postgres from "npm:postgres@3.4.5";

const db=postgres(Deno.env.get("SUPABASE_DB_URL")!,{max:1,prepare:false,idle_timeout:10,connect_timeout:5});
const headers={"Content-Type":"application/json","Cache-Control":"no-store","X-Content-Type-Options":"nosniff"};
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers});
const endpoint="https://bnlwciukxfpsmdbjhclr.supabase.co/functions/v1/ff360-supplier-snapshot";
Deno.serve(async(req:Request)=>{
  if(req.method!=="POST") return reply({status:"method_not_allowed"},405);
  let ticket="";
  try{
    const raw=await req.text();
    if(raw.length>512)return reply({status:"invalid_request"},400);
    const body=JSON.parse(raw);
    if(body?.kind==="menu-v1"){
      if(Object.keys(body).length!==4||!Number.isSafeInteger(body.revision)||body.revision<1||!Number.isSafeInteger(body.epoch)||typeof body.signature!=="string"||! /^[a-f0-9]{64}$/.test(body.signature))return reply({status:"invalid_request"},400);
      try{
        const c=await db`select ff_private.ff360_menu_event_claim(${body.revision}::bigint,${body.epoch}::bigint,${body.signature}) as claimed`;
        if(c[0]?.claimed!==true)return reply({status:"unchanged"});
        const res=await fetch("https://bnlwciukxfpsmdbjhclr.supabase.co/rest/v1/rpc/ff_public_menu_live",{method:"POST",headers:{"apikey":"sb_publishable_g7KPUEZVmCw9zwoG2YQp0w_bfcErTgm","Content-Type":"application/json"},body:"{}",redirect:"error",signal:AbortSignal.timeout(10000)});
        if(!res.ok)throw new Error("menu unavailable");
        const raw=await res.text();if(new TextEncoder().encode(raw).length>200000)throw new Error("oversize");
        const a=await db`select ff_private.ff360_menu_event_apply(${body.revision}::bigint,${db.json(JSON.parse(raw))}::jsonb) as result`;
        return reply(a[0]?.result||{status:"unavailable"});
      }catch(e){const code=(e as {code?:string})?.code;return reply({status:code==="42501"?"unauthorized":"menu_sync_failed",diagnostic:typeof code==="string"&&/^[0-9A-Z]{5}$/.test(code)?code:"unavailable"},code==="42501"?401:503);}
    }
    if(body?.kind==="supplier-v1"){
      if(Object.keys(body).length!==4||!Number.isSafeInteger(body.revision)||body.revision<1||!Number.isSafeInteger(body.epoch)||typeof body.signature!=="string"||! /^[a-f0-9]{64}$/.test(body.signature))return reply({status:"invalid_request"},400);
      try{const r=await db`select ff_private.ff360_supplier_sync_signal(${body.revision}::bigint,${body.epoch}::bigint,${body.signature}) as status`;return reply({status:r[0]?.status});}
      catch(e){return reply({status:(e as {code?:string})?.code==="42501"?"unauthorized":"signal_failed"},(e as {code?:string})?.code==="42501"?401:503);}
    }
    if(!body||Object.keys(body).length!==1||typeof body.ticket!=="string"||! /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(body.ticket))return reply({status:"invalid_request"},400);
    ticket=body.ticket;
  }catch{return reply({status:"invalid_request"},400);}
  let claimed=false;let stage='claim';
  try{
    const row=await db`select ff_private.ff360_supplier_sync_claim(${ticket}::uuid) as token`;
    const token=row[0]?.token;
    if(typeof token!=="string"||! /^[a-f0-9]{64}$/.test(token))return reply({status:"unauthorized"},401);
    claimed=true;
    stage='fetch';const res=await fetch(endpoint,{method:"POST",headers:{"x-ff360-read-token":token,"Content-Type":"application/json"},body:"{}",redirect:"error",signal:AbortSignal.timeout(12000)});
    if(!res.ok)throw new Error('source_http_'+res.status);stage='read';
    const reader=res.body?.getReader();
    if(!reader)throw new Error("empty_snapshot");
    let size=0;const decoder=new TextDecoder();let payload="";
    try{
      for(;;){const r=await reader.read();if(r.done)break;size+=r.value.byteLength;if(size>2000000)throw new Error("oversize");payload+=decoder.decode(r.value,{stream:true});}
      payload+=decoder.decode();
    }finally{await reader.cancel().catch(()=>{});}
    stage='apply';const result=await db`select ff_private.ff360_supplier_sync_finish(${ticket}::uuid,${db.json(JSON.parse(payload))}::jsonb) as result`;
    // Only non-sensitive revision, count, status leave this worker.
    const v=result[0]?.result;
    return reply({status:v?.status,revision:v?.revision,count:v?.count});
  }catch(e){
    const code=(e as {code?:string})?.code;const msg=(e as Error)?.message;const known=['invalid supplier snapshot','supplier snapshot digest or revision invalid','stale or conflicting supplier revision','duplicate or missing supplier identity','supplier field contract invalid','supplier field invalid'];const diagnostic=typeof msg==='string'&&known.includes(msg)?msg:typeof code==='string'&&/^[0-9A-Z]{5}$/.test(code)?code:typeof msg==='string'&&/^source_http_[0-9]{3}$/.test(msg)?msg:'unspecified';
    if(claimed)try{await db`select ff_private.ff360_supplier_sync_finish(${ticket}::uuid,null::jsonb)`;}catch{/* next schedule expires ticket */}
    return reply({status:"sync_failed",stage,diagnostic},503);
  }
});
