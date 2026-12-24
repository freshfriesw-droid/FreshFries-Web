// F10 #116 / PR #368 — source-only static publication boundary.
// Gitignore model, not provider deployment or HTTP parity evidence.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {execFileSync,spawnSync} from 'node:child_process';
import assert from 'node:assert/strict';

function audit(ignore,config,entries){
  const check=(ok,message)=>{if(!ok)throw Error(message)};
  const lines=ignore.split(/\r?\n/).map(x=>x.trim()).filter(x=>x&&!x.startsWith('#'));
  check(lines.shift()==='*','missing deny-by-default rule');
  const dirs=new Set(), allowed=new Set();
  for(const line of lines){
    check(line.startsWith('!/'),'only anchored explicit exceptions permitted');
    const p=line.slice(2), isDir=p.endsWith('/'), name=isDir?p.slice(0,-1):p;
    check(name.split('/').every(x=>/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(x)),'invalid or wildcard exception');
    check(!dirs.has(name)&&!allowed.has(name),'duplicate exception');
    const parent=name.includes('/')?name.slice(0,name.lastIndexOf('/')):'';
    check(!parent||dirs.has(parent),'parent directory must be explicitly opened first');
    (isDir?dirs:allowed).add(name);
  }
  const cfg=JSON.parse(config);
  check(cfg.name==='freshfries-web'&&cfg.assets?.directory==='.'&&Object.hasOwn(cfg,'previews'),'unexpected Worker target/config');
  check(Object.keys(cfg).every(k=>['name','compatibility_date','workers_dev','preview_urls','assets','previews'].includes(k))
    &&Object.keys(cfg.assets).length===1&&cfg.previews&&Object.keys(cfg.previews).length===0,'unexpected runtime, route or fallback change');
  const roots=['index.html','sw.js','manifest.webmanifest','offline.html','favicon.ico','apple-touch-icon.png'];
  const need=new Set(roots);
  for(const p of ['index.html','sw.js','offline.html']){
    check(typeof entries[p]==='string','missing root source '+p);
    const re=new RegExp("[\"'"+String.fromCharCode(96)+"]((?:(?:\\./|/)?(?:assets|scripts|styles)/)[A-Za-z0-9_./-]+\\.(?:js|mjs|css|png|jpg|jpeg|webp|svg|ico|woff2?))(?:[?#][^\"'"+String.fromCharCode(96)+"\\s<>]*)?[\"'"+String.fromCharCode(96)+"]",'gi');
    for(const match of entries[p].matchAll(re))need.add(match[1].replace(/^\.?\//,''));
  }
  // A published module also needs the modules it imports.
  for(const p of need)if(p.endsWith('.mjs')&&typeof entries[p]==='string'){
    for(const match of entries[p].matchAll(/^\s*(?:import|export)\b[^'"]*['"]\.\/([A-Za-z0-9_.-]+\.mjs)['"]/gm))need.add(p.slice(0,p.lastIndexOf('/')+1)+match[1]);
  }
  const manifest=JSON.parse(entries['manifest.webmanifest']);
  check(Array.isArray(manifest.icons)&&manifest.icons.length>0,'manifest missing icons');
  for(const item of [manifest.start_url,...manifest.icons.map(i=>i.src)]){
    check(typeof item==='string'&&item.startsWith('./'),'unexpected manifest URL');
    need.add(item.slice(2).split(/[?#]/)[0]);
  }
  for(const p of need)check(allowed.has(p),'missing required asset '+p);
  for(const p of allowed)check(need.has(p),'unreferenced allowlist file '+p);
  return {allowed:[...allowed].sort(),required:need.size};
}
const read=p=>fs.readFileSync(p,'utf8');
const ignore=read('.assetsignore'),config=read('wrangler.jsonc');
const entries=Object.fromEntries(['index.html','sw.js','offline.html','manifest.webmanifest',...fs.readdirSync('scripts').filter(n=>n.endsWith('.mjs')).map(n=>'scripts/'+n)].map(p=>[p,read(p)]));
const {allowed,required}=audit(ignore,config,entries);
const tracked=execFileSync('git',['ls-files','-z'],{encoding:'utf8'}).split('\0').filter(Boolean);
for(const p of allowed){
  assert(tracked.includes(p),'untracked allowlist file '+p);
  assert(fs.lstatSync(p).isFile(),'asset must be a regular file '+p);
  for(let parent=path.dirname(p);parent!=='.';parent=path.dirname(parent))assert(fs.lstatSync(parent).isDirectory(),'non-directory asset ancestor '+parent);
}
// Evaluate gitignore semantics in a clean local Git repository, including untracked sentinels.
const fake=['.env','docs/negative-control.md','scripts/negative-control.test.mjs','assets/nested/negative-control.json','styles/negative-control.css','supabase/migrations/negative-control.sql','account/negative-control.html','wrangler.jsonc','.assetsignore'];
const tmp=fs.mkdtempSync(path.join(os.tmpdir(),'ff360-asset-qa-'));
try{
  execFileSync('git',['init','-q',tmp]);
  fs.writeFileSync(path.join(tmp,'.gitignore'),ignore);
  const candidates=[...new Set([...tracked,...fake])];
  const result=spawnSync('git',['-C',tmp,'-c','core.excludesFile=/dev/null','check-ignore','--no-index','-z','--stdin'],{input:candidates.join('\0')+'\0',encoding:'utf8',maxBuffer:16*1024*1024});
  assert.equal(result.status,0,result.stderr);
  const ignored=new Set(result.stdout.split('\0').filter(Boolean));
  assert.deepEqual(candidates.filter(p=>!ignored.has(p)).sort(),allowed,'gitignore selection differs from exact runtime allowlist');
  for(const p of fake)assert(ignored.has(p),'unexpected published sentinel '+p);
}finally{fs.rmSync(tmp,{recursive:true,force:true});}
const bad=[ignore.replace(/^\*$/m,'**/*.txt'),ignore+'\n!/scripts/**\n',ignore.replace('!/sw.js\n',''),ignore+'\n!/scripts/qa-extra.js\n',ignore.replace('!/assets/\n',''),ignore+'\n!/scripts/../extra.js\n',ignore+'\n!/index.html\n'];
for(const mutant of bad)assert.throws(()=>audit(mutant,config,entries));
for(const change of [{name:'other-worker'},{routes:['example.invalid']},{assets:{directory:'.',not_found_handling:'single-page-application'}}]){
  assert.throws(()=>audit(ignore,JSON.stringify({...JSON.parse(config),...change}),entries));
}
console.log('PASS: '+required+' referenced runtime/PWA files, '+fake.length+' excluded sentinel paths, '+(bad.length+3)+' negative controls');
