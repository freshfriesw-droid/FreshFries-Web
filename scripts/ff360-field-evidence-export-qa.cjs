const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const html=fs.readFileSync('index.html','utf8'),start=html.indexOf('// v38.17 — manager-only integrated QA runs.'),end=html.indexOf('// v38.18 | Privacy-preserving',start);
assert(start>=0&&end>start);
const nodes=new Map(),downloads=[],toasts=[];let reply,reads=0,closed=false;
const el=id=>{if(!nodes.has(id))nodes.set(id,{value:'',disabled:false,innerHTML:'',textContent:'',style:{},classList:{add(){},toggle(){},contains(){return closed}},addEventListener(){}});return nodes.get(id)};
const ctx=vm.createContext({$:el,data:{role:'manager'},user:{id:'owner'},window:{ff360ReportWorkbook:rows=>new Blob([JSON.stringify(rows)])},Blob,URL:{createObjectURL:b=>{downloads.push(b);return 'blob:qa'},revokeObjectURL(){}},document:{createElement:()=>({click(){},remove(){}}),body:{appendChild(){}}},setTimeout:()=>{},toast:x=>toasts.push(x),rpc:async()=>{reads++;return await reply},draw(){},resetUI(){}});
vm.runInContext(html.slice(start,end)+';globalThis.qa={rows:ff47EvidenceRows,csv:ff47CsvCell,export:ff47ExportEvidence,seed:d=>{ff47Detail=d;},change:()=>ff47DetailRequest++,reset:ff47Reset};',ctx);
const id='run-1',d={run:{id,release_version:'QA',title:'QA',state:'in_progress'},summary:{total:2,passed:1,failed:0,blocked:0,not_tested:1},cases:[{key:'k1',category:'A',title:'QA',priority:'P0',expected:'QA',notes:'=1+1',state:'passed',tested_at:'2026-12-06T12:00:00Z'},{key:'k2',category:'B',title:'QA2',priority:'P1',expected:'QA',notes:'',state:'not_tested',tested_at:null}],catalog_coverage:{active:3,missing:1,changed:0,retired:0},production_certified:false};
assert.equal(ctx.qa.rows(d,id).length,3);assert(ctx.qa.rows(d,id)[1].includes('تطوير فقط؛ لا اعتماد إطلاق'));assert.equal(ctx.qa.csv('\u200b=1+1'),"\"'\u200b=1+1\"");
for(const mutate of [x=>x.summary.passed=2,x=>x.cases[1].key='k1',x=>x.catalog_coverage.missing=0,x=>x.production_certified=true,x=>x.cases[1].tested_at='2026-12-06T12:00:00Z']){const x=structuredClone(d);mutate(x);assert.equal(ctx.qa.rows(x,id),null);}
(async()=>{
 el('ff47Runs').value=id;ctx.qa.seed(d);reply=Promise.resolve(d);await ctx.qa.export('csv');assert.equal(reads,1);assert.equal(downloads.length,1);assert((await downloads[0].text()).includes("'=1+1"));
 await ctx.qa.export('xlsx');assert.equal(reads,2);assert.equal(downloads.length,2);
 let release;reply=new Promise(r=>release=r);const pending=ctx.qa.export('csv');ctx.qa.change();release(d);await pending;assert.equal(downloads.length,2);
 ctx.qa.seed(d);reply=Promise.reject(Error('denied'));await ctx.qa.export('csv');assert.equal(downloads.length,2);assert(toasts.length>0);
 ctx.qa.seed(d);reply=new Promise(r=>release=r);const logout=ctx.qa.export('csv');ctx.qa.reset();ctx.user.id='other';release(d);await logout;assert.equal(downloads.length,2);
 console.log('PASS field evidence exact coverage/summary validation, formula defense, fresh CSV/XLSX, stale selection, revoked access and logout');
})().catch(e=>{console.error(e);process.exitCode=1});
