import postgres from 'npm:postgres@3.4.5';
import {createClient} from 'npm:@supabase/supabase-js@2.48.1';
const sql=postgres(Deno.env.get('SUPABASE_DB_URL')!,{max:1,prepare:false});
const auth=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_ANON_KEY')!,{auth:{persistSession:false,autoRefreshToken:false}});
const origin='https://freshfriesz.com';
const headers={'Content-Type':'application/json','Cache-Control':'no-store','Access-Control-Allow-Origin':origin,'Access-Control-Allow-Headers':'authorization, apikey, content-type','Access-Control-Allow-Methods':'POST, OPTIONS','Vary':'Origin'};
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers});
Deno.serve(async req=>{
 if(req.headers.get('origin')&&req.headers.get('origin')!==origin)return reply({ok:false,error:'origin'},403);
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
 if(req.method!=='POST')return reply({ok:false,error:'method'},405);
 try{
 const jwt=req.headers.get('authorization')?.match(/^Bearer (\S+)$/i)?.[1];
 if(!jwt)return reply({ok:false,error:'unauthorized'},401);
 const {data,error}=await auth.auth.getUser(jwt);if(error||!data.user)return reply({ok:false,error:'unauthorized'},401);
 const claims=JSON.parse(atob(jwt.split('.')[1].replace(/-/g,'+').replace(/_/g,'/')));
 if(claims.sub!==data.user.id||! /^[a-f0-9-]{36}$/i.test(claims.session_id||''))return reply({ok:false,error:'session'},401);
 const raw=await req.text();if(raw.length>50000)return reply({ok:false,error:'size'},413);
 const b=JSON.parse(raw);
 if(b.action==='list'&&['supplier','employee'].includes(b.domain)){
 const [row]=await sql`select ff_private.ff360_master_editor_list(${data.user.id}::uuid,${claims.session_id}::uuid,${b.domain}) as result`;
 return reply({ok:true,result:row.result});
 }
 if(b.action==='save'&&b.request&&typeof b.request==='object'){
 const [row]=await sql`select ff_private.ff360_master_editor_sign(${data.user.id}::uuid,${claims.session_id}::uuid,${sql.json(b.request)}::jsonb) as result`;
 const response=await fetch('https://bnlwciukxfpsmdbjhclr.supabase.co/functions/v1/ff360-master-edit-source',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(row.result),redirect:'error',signal:AbortSignal.timeout(15000)});
 const result=await response.json();return reply(result,response.status);
 }
 return reply({ok:false,error:'invalid_request'},400);
 }catch(e){const c=(e as {code?:string}).code;return reply({ok:false,error:c==='42501'?'unauthorized':c==='40001'?'conflict':'invalid_or_unavailable'},c==='42501'?403:c==='40001'?409:503)}
});
