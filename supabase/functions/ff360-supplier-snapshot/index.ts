import postgres from "npm:postgres@3.4.5";

const db = postgres(Deno.env.get("SUPABASE_DB_URL")!, {max:1, prepare:false, idle_timeout:10, connect_timeout:5});
const headers = {"Content-Type":"application/json","Cache-Control":"no-store","X-Content-Type-Options":"nosniff"};
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers});
Deno.serve(async (req:Request)=>{
  if(req.method!=="POST") return reply({status:"method_not_allowed"},405);
  const token=req.headers.get("x-ff360-read-token")??"";
  if(!/^[a-f0-9]{64}$/.test(token)) return reply({status:"unauthorized"},401);
  try {
    const bytes=new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(token)));
    const fingerprint=Array.from(bytes,b=>b.toString(16).padStart(2,"0")).join("");
    const menu=req.headers.get("x-ff360-domain")==="menu";
    const rows=menu?await db`select public.ff_public_menu_live() as snapshot from kh.ff360_supplier_sync_source where singleton and reader_fingerprint=${fingerprint}`:await db`select kh.ff360_supplier_snapshot(${fingerprint}) as snapshot`;
    if(menu&&!rows.length)return reply({status:"unauthorized"},401);
    if(rows.length!==1||!rows[0].snapshot) return reply({status:"unavailable"},503);
    const body=JSON.stringify(rows[0].snapshot);
    if(new TextEncoder().encode(body).length>2000000) return reply({status:"snapshot_too_large"},503);
    return new Response(body,{headers});
  } catch(e) {
    const code=(e as {code?:string})?.code;
    return reply({status:code==="42501"?"unauthorized":"unavailable"},code==="42501"?401:503);
  }
});
