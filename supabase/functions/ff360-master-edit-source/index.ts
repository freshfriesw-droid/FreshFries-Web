import postgres from 'npm:postgres@3.4.5';
const sql=postgres(Deno.env.get('SUPABASE_DB_URL')!,{max:1,prepare:false});
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{'Content-Type':'application/json','Cache-Control':'no-store'}});
Deno.serve(async req=>{
 if(req.method!=='POST')return reply({ok:false,error:'method'},405);
 try{
 const raw=await req.text();if(raw.length>60000)return reply({ok:false,error:'size'},413);
 const b=JSON.parse(raw);if(!b||typeof b.payload!=='object'||!b.payload||!/^[a-f0-9]{64}$/.test(b.signature||''))return reply({ok:false,error:'unauthorized'},401);
 const [row]=await sql`select kh.ff360_apply_master_edit(${sql.json(b.payload)}::jsonb,${b.signature}) as result`;
 return reply({ok:true,result:row.result});
 }catch(e){const c=(e as {code?:string}).code;return reply({ok:false,error:c==='40001'||c==='23505'?'conflict':c==='42501'?'unauthorized':'invalid_or_unavailable'},c==='42501'?401:c==='40001'||c==='23505'?409:['22023','23514','22P02'].includes(c||'')?400:503)}
});
