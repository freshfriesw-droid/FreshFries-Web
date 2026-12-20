import {test} from 'node:test';import assert from 'node:assert/strict';import {beginOAuthPopup} from '../scripts/ff360-google-oauth.mjs';
const O='https://freshfriesz.com',P='/api/google/oauth/',S='a'.repeat(43),T='fixture.header.signature';const good='https://accounts.google.com/o/oauth2/v2/auth?'+new URLSearchParams({client_id:'fixture',redirect_uri:O+P+'callback',response_type:'code',scope:'https://www.googleapis.com/auth/business.manage',access_type:'offline',prompt:'consent',code_challenge_method:'S256',state:S,code_challenge:'b'.repeat(43)});
function f({url=good,blocked=false}={}){let listener,navigate,close=0,token=T,calls=[],ready;const moved=new Promise(r=>ready=r);const popup={closed:false,location:{replace(u){navigate=u;ready();}},close(){close++;this.closed=true;}};const win={location:{origin:O},open:()=>blocked?null:popup,addEventListener:(_n,h)=>listener=h,removeEventListener:()=>listener=null,setTimeout,clearTimeout};const fetcher=async(u,o)=>{calls.push({url:u,headers:o.headers,body:JSON.parse(o.body)});return Response.json(u.endsWith('/start')?{authorizationUrl:url}:{connected:true});};return{win,popup,moved,get navigate(){return navigate;},get close(){return close;},get calls(){return calls;},getAccessToken:async()=>token,token:t=>token=t,fetcher,send:(data,origin=O,source=popup)=>listener?.({data,origin,source})};}
const msg={type:'ff360-google-oauth',state:S,code:'synthetic_code'};
test('popup opens synchronously then exact Google URL, finish uses current bearer only',async()=>{const a=f(),p=beginOAuthPopup(a);await a.moved;assert.equal(a.navigate,good);a.token('fixture.refreshed.signature');a.send(msg);assert.deepEqual(await p,{connected:true});assert.equal(a.close,1);assert.equal(a.calls.length,2);assert.equal(a.calls[1].headers.Authorization,'Bearer fixture.refreshed.signature');assert.deepEqual(a.calls[1].body,{state:S,code:'synthetic_code'});assert.ok(!a.navigate.includes(T));});
test('foreign origin, wrong popup, state mismatch and extra fields ignored',async()=>{const a=f(),p=beginOAuthPopup(a);await a.moved;a.send(msg,'https://evil.example');a.send(msg,O,{});a.send({...msg,state:'c'.repeat(43)});a.send({...msg,extra:'unexpected'});assert.equal(a.calls.length,1);a.send(msg);a.send(msg);await p;assert.equal(a.calls.length,2);});
test('arbitrary authorization URL rejected without navigation',async()=>{const a=f({url:'https://evil.example/'});await assert.rejects(beginOAuthPopup(a),/OAUTH_REQUEST_FAILED/);assert.equal(a.navigate,undefined);assert.equal(a.close,1);});
test('blocked popup does not fetch',()=>{const a=f({blocked:true});assert.throws(()=>beginOAuthPopup(a),/POPUP_BLOCKED/);assert.equal(a.calls.length,0);});
test('session reset cancels flow and closes popup',async()=>{const a=f(),c=new AbortController(),p=beginOAuthPopup({...a,signal:c.signal});await a.moved;c.abort();await assert.rejects(p,/SESSION_CHANGED/);a.send(msg);assert.equal(a.calls.length,1);assert.equal(a.close,1);});
test('timeout closes abandoned popup without finish request',async()=>{const a=f();await assert.rejects(beginOAuthPopup({...a,timeoutMs:10}),/OAUTH_TIMEOUT/);assert.equal(a.calls.length,1);assert.equal(a.close,1);});

import {createOAuthClient} from '../scripts/ff360-google-oauth.mjs';
function transportFixture({valid=true,reply}={}){
 let alive=valid,calls=[],reads=0;
 const fetcher=async(url,options)=>{calls.push({url,options});const action=url.split('/').pop();return Response.json(reply??(action==='health'?{service:'ff360-oauth',configuredForActivation:false}:action==='prepare'?{prepared:true}:{state:'connected'}));};
 const c=createOAuthClient({origin:O,current:()=>alive,fetcher,getAccessToken:async()=>{reads++;return T;}});
 return {c,calls,get reads(){return reads;},invalidate:()=>alive=false};
}
test('health is read-only and carries no bearer; prepare requires explicit confirmation',async()=>{
 const a=transportFixture();assert.deepEqual(await a.c.health(),{serverEnabled:false});assert.equal(a.reads,0);assert.equal(a.calls[0].options.headers.Authorization,undefined);assert.equal(a.calls[0].options.credentials,'omit');
 await assert.rejects(a.c.prepare(false),/CONFIRM_REQUIRED/);assert.equal(a.calls.length,1);
 assert.deepEqual(await a.c.prepare(true),{prepared:true});
 assert.equal(a.calls[1].url,O+P+'prepare');assert.equal(a.calls[1].options.method,'POST');assert.equal(a.calls[1].options.referrerPolicy,'strict-origin');assert.equal(a.calls[1].options.mode,'same-origin');assert.equal(a.calls[1].options.headers.Authorization,'Bearer '+T);assert.deepEqual(JSON.parse(a.calls[1].options.body),{confirm:'prepare_google_oauth'});
});
test('status accepts only exact known state and rejects arbitrary response fields',async()=>{
 const a=transportFixture();assert.deepEqual(await a.c.status(),{state:'connected'});
 const b=transportFixture({reply:{state:'connected',refresh_token:'fixture'}});await assert.rejects(b.c.status(),/INVALID_RESPONSE/);
 const c=transportFixture({reply:{service:'ff360-oauth',configuredForActivation:'false'}});await assert.rejects(c.c.health(),/INVALID_RESPONSE/);
});
test('stale UI cannot issue request and session loss during token retrieval prevents transport',async()=>{
 const a=transportFixture({valid:false});await assert.rejects(a.c.prepare(true),/SESSION_CHANGED/);assert.equal(a.calls.length,0);
 let alive=true,requests=0;
 const c=createOAuthClient({origin:O,current:()=>alive,getAccessToken:async()=>{alive=false;return T;},fetcher:async()=>{requests++;return Response.json({prepared:true});}});
 await assert.rejects(c.prepare(true),/SESSION_CHANGED/);assert.equal(requests,0);
});
test('wrong origin denied, stale response rejected and no arbitrary action exposed',async()=>{
 assert.throws(()=>createOAuthClient({origin:'https://evil.example',current:()=>true,getAccessToken:async()=>T}),/CONFIG_REQUIRED/);
 let alive=true;const c=createOAuthClient({origin:O,current:()=>alive,getAccessToken:async()=>T,fetcher:async()=>{alive=false;return Response.json({prepared:true});}});
 await assert.rejects(c.prepare(true),/SESSION_CHANGED/);assert.equal(c.fetch,undefined);
});

test('server error codes are allowlisted and arbitrary response data is not exposed',async()=>{
 for(const [error,expected] of [['FORBIDDEN','FORBIDDEN'],['PREPARE_ORIGIN_DENIED','PREPARE_ORIGIN_DENIED'],['PREPARE_AUTH_CHECK_FAILED','PREPARE_AUTH_CHECK_FAILED'],['OWNER_MISMATCH','OWNER_MISMATCH'],['unexpected-private-detail','OAUTH_REQUEST_FAILED']]){
  const c=createOAuthClient({origin:O,current:()=>true,getAccessToken:async()=>T,fetcher:async()=>Response.json({error,secret:'fixture'},{status:403})});
  await assert.rejects(c.prepare(true),e=>e.code===expected&&e.message===expected);
 }
});

test('menu audit accepts only fixed ordered branches and counts; no arbitrary fields',async()=>{
 const v={mode:'read_only',branches:['cairo','sam_mall','khamseen'].map((branch,i)=>({branch,menus:1,sections:2,items:3,options:0,linkedItems:2,distinctMedia:2,sha256:String(i).repeat(64)}))};
 const a=transportFixture({reply:v});assert.deepEqual(await a.c.menuAudit(),v);assert.equal(a.calls[0].url,O+P+'menu-audit');assert.deepEqual(JSON.parse(a.calls[0].options.body),{});
 for(const bad of [{...v,token:'fixture'},{...v,branches:[v.branches[1],v.branches[0],v.branches[2]]},{...v,branches:v.branches.map(x=>({...x,items:-1}))}])await assert.rejects(transportFixture({reply:bad}).c.menuAudit(),/INVALID_RESPONSE/);
});

test('D168 comparison is opt-in, strictly validated, never receives raw provider fields',async()=>{
 const v={mode:'read_only',branches:['cairo','sam_mall','khamseen'].map((branch,i)=>({branch,menus:1,sections:2,items:3,options:0,linkedItems:2,distinctMedia:2,sha256:String(i).repeat(64)})),comparison:[{branch:'sam_mall',content:'match',imageLinkCounts:'different'},{branch:'khamseen',content:'not_comparable',imageLinkCounts:'not_comparable'}]};
 const a=transportFixture({reply:v});assert.deepEqual(await a.c.menuAudit(true),v);assert.deepEqual(JSON.parse(a.calls[0].options.body),{comparison:'d168'});
 await assert.rejects(a.c.menuAudit(false),/INVALID_RESPONSE/);
 await assert.rejects(a.c.menuAudit('d168'),/INVALID_REQUEST/);
 const {comparison,...legacy}=v;await assert.rejects(transportFixture({reply:legacy}).c.menuAudit(true),/INVALID_RESPONSE/);
 for(const comparison of [[v.comparison[1],v.comparison[0]],[{...v.comparison[0],imageLinkCounts:'not_comparable'},v.comparison[1]],[v.comparison[0],{...v.comparison[1],imageLinkCounts:'match'}],[{...v.comparison[0],raw:'secret'},v.comparison[1]]])await assert.rejects(transportFixture({reply:{...v,comparison}}).c.menuAudit(true),/INVALID_RESPONSE/);
});

test('closed readiness is unauthenticated and accepts only exact safe stages/status',async()=>{
 for(const [data,status,ok] of [[{ready:true,stage:'ready'},200,true],[{ready:false,stage:'vault_key_format'},503,true],[{ready:true,stage:'owner_format'},200,false],[{ready:false,stage:'private fixture'},503,false],[{ready:false,stage:'owner_format',secret:'fixture'},503,false],[{ready:false,stage:'owner_format'},200,false]]){
  let calls=0;const c=createOAuthClient({origin:O,current:()=>true,getAccessToken:async()=>{throw Error('must not read token');},fetcher:async(u,opts)=>{calls++;assert.equal(u,O+P+'readiness');assert.equal(opts.headers.Authorization,undefined);assert.equal(opts.method,undefined);return Response.json(data,{status});}});
  if(ok)assert.deepEqual(await c.readiness(),data);else await assert.rejects(c.readiness(),/INVALID_RESPONSE/);
  assert.equal(calls,1);
 }
});
test('stop requires confirmation, current bearer and exact sanitized result',async()=>{
 const a=transportFixture({reply:{stopped:true}});
 await assert.rejects(a.c.stop(false),/CONFIRM_REQUIRED/);assert.equal(a.calls.length,0);
 assert.deepEqual(await a.c.stop(true),{stopped:true});assert.equal(a.calls[0].url,O+P+'stop');assert.deepEqual(JSON.parse(a.calls[0].options.body),{});assert.equal(a.calls[0].options.headers.Authorization,'Bearer '+T);
 await assert.rejects(transportFixture({reply:{stopped:true,token:'fixture'}}).c.stop(true),/INVALID_RESPONSE/);
 a.invalidate();await assert.rejects(a.c.stop(true),/SESSION_CHANGED/);assert.equal(a.calls.length,1);
});

test('D168 image preview is restricted to approved targets and exact bounded responses',async()=>{
 const scanId='12345678-1234-4234-8234-123456789abc',input={target:'sam_mall',action:'start'},v={mode:'preview_only',target:'sam_mall',scanId,revision:0,phase:'inventory',sourcePhotos:2,targetPhotos:0,checkedPhotos:0};
 const a=transportFixture({reply:v});assert.deepEqual(await a.c.menuCopyPreview(input),v);assert.equal(a.calls[0].url,O+P+'menu-copy-preview');assert.deepEqual(JSON.parse(a.calls[0].options.body),input);
 for(const bad of [{...input,target:'cairo'},{...input,write:true},{...input,action:'advance',scanId,revision:-1}])await assert.rejects(a.c.menuCopyPreview(bad),/INVALID_REQUEST/);
 assert.equal(a.calls.length,1);
 for(const bad of [{...v,target:'khamseen'},{...v,revision:1},{...v,phase:'complete'},{...v,checkedPhotos:3},{...v,sourcePhotos:2001},{...v,token:'fixture'}])await assert.rejects(transportFixture({reply:bad}).c.menuCopyPreview(input),/INVALID_RESPONSE/);
 const next={target:'sam_mall',action:'advance',scanId,revision:0},done={...v,revision:1,phase:'complete',targetPhotos:2,checkedPhotos:4,result:'blocked_media',missingPhotos:1,ambiguousPhotos:0,matchedPhotos:1};
 assert.deepEqual(await transportFixture({reply:done}).c.menuCopyPreview(next),done);
 for(const bad of [{...done,revision:2},{...done,scanId:'12345678-1234-4234-8234-123456789abd'},{...done,checkedPhotos:3},{...done,fingerprint:'fixture'},{...done,result:'write_ready'}])await assert.rejects(transportFixture({reply:bad}).c.menuCopyPreview(next),/INVALID_RESPONSE/);
 a.invalidate();await assert.rejects(a.c.menuCopyPreview(input),/SESSION_CHANGED/);assert.equal(a.calls.length,1);
});

test('D168 status accepts only the current read-only checkpoint response, never restarts or exposes private values',async()=>{const input={target:'sam_mall',action:'status'},v={mode:'preview_only',target:'sam_mall',scanId:'12345678-1234-4234-8234-123456789abc',revision:7,phase:'photos',sourcePhotos:2,targetPhotos:2,checkedPhotos:3};const a=transportFixture({reply:v});assert.deepEqual(await a.c.menuCopyPreview(input),v);assert.deepEqual(JSON.parse(a.calls[0].options.body),input);const done={...v,revision:8,phase:'complete',checkedPhotos:4,result:'unchanged',missingPhotos:0,ambiguousPhotos:0,matchedPhotos:2};assert.deepEqual(await transportFixture({reply:done}).c.menuCopyPreview(input),done);for(const bad of [{...v,revision:-1},{...v,revision:10000},{...v,target:'khamseen'},{...v,token:'private'},{...done,fingerprint:'private'}])await assert.rejects(transportFixture({reply:bad}).c.menuCopyPreview(input),/INVALID_RESPONSE/);await assert.rejects(a.c.menuCopyPreview({...input,scanId:v.scanId}),/INVALID_REQUEST/);assert.equal(a.calls.length,1);});

test('D168 pins the validated preview request across the asynchronous session read',async()=>{
 const scanId='12345678-1234-4234-8234-123456789abc';
 const reply={mode:'preview_only',target:'sam_mall',scanId,revision:0,phase:'inventory',sourcePhotos:2,targetPhotos:0,checkedPhotos:0};
 const a=transportFixture({reply}),input={target:'sam_mall',action:'start'};
 const pending=a.c.menuCopyPreview(input);
 input.target='khamseen';input.action='status';input.extra=true;
 assert.deepEqual(await pending,reply);
 assert.deepEqual(JSON.parse(a.calls[0].options.body),{target:'sam_mall',action:'start'});
 const inherited=Object.assign(Object.create({toJSON:()=>({target:'khamseen',action:'start'})}),{target:'sam_mall',action:'start'});
 await a.c.menuCopyPreview(inherited);
 assert.deepEqual(JSON.parse(a.calls[1].options.body),{target:'sam_mall',action:'start'});
});

test('D168 reconciles preview phases and distinct image counts before display',async()=>{
 const scanId='12345678-1234-4234-8234-123456789abc',input={target:'sam_mall',action:'status'};
 const done={mode:'preview_only',target:'sam_mall',scanId,revision:12,phase:'complete',sourcePhotos:3,targetPhotos:2,checkedPhotos:5,result:'blocked_media',missingPhotos:1,ambiguousPhotos:0,matchedPhotos:1};
 const check=reply=>transportFixture({reply}).c.menuCopyPreview(input);
 // More than one source may reference a single target. Do not require equality.
 for(const v of [done,{...done,missingPhotos:0,ambiguousPhotos:1,matchedPhotos:0},{...done,missingPhotos:0,result:'unchanged'}])assert.deepEqual(await check(v),v);
 for(const patch of [{missingPhotos:0},{missingPhotos:3},{matchedPhotos:3},{result:'different'},{result:'unchanged'},{ambiguousPhotos:1,targetPhotos:2},{targetPhotos:0,checkedPhotos:3}])
  await assert.rejects(check({...done,...patch}),/INVALID_RESPONSE/);
 const partial={mode:'preview_only',target:'sam_mall',scanId,revision:2,sourcePhotos:3,targetPhotos:2,checkedPhotos:1};
 for(const phase of ['inventory','verify_inventory','finalize'])await assert.rejects(check({...partial,phase}),/INVALID_RESPONSE/);
});

test('denied popup cannot become a connection even with a contradictory finish reply',async()=>{
 const a=f(),p=beginOAuthPopup(a);await a.moved;
 a.send({type:'ff360-google-oauth',state:S,error:'access_denied'});
 a.send(msg);
 await assert.rejects(p,/OAUTH_REQUEST_FAILED/);
 assert.equal(a.calls.length,2);
 assert.deepEqual(a.calls[1].body,{state:S,error:'access_denied'});
 assert.equal(a.close,1);
});

test('D168 validates inventory bounds and cross-branch comparison evidence',async()=>{
 const rows=['cairo','sam_mall','khamseen'].map((branch,i)=>({branch,menus:1,sections:1,items:2,options:1,linkedItems:1,distinctMedia:2,sha256:String(i).repeat(64)}));
 const check=(patch={},verdict={})=>transportFixture({reply:{mode:'read_only',branches:[rows[0],{...rows[1],...patch},rows[2]],comparison:[
  {branch:'sam_mall',content:'match',imageLinkCounts:'match',...verdict},
  {branch:'khamseen',content:'different',imageLinkCounts:'not_comparable'}
 ]}}).c.menuAudit(true);
 for(const patch of [{menus:31},{sections:201},{items:5001},{options:201},{linkedItems:3},{distinctMedia:0},{distinctMedia:201},{items:3},{options:2},{linkedItems:0}])
  await assert.rejects(check(patch),/INVALID_RESPONSE/);
 await assert.rejects(check({sha256:rows[0].sha256},{imageLinkCounts:'different'}),/INVALID_RESPONSE/);
 await assert.rejects(check({sha256:rows[0].sha256,distinctMedia:1}),/INVALID_RESPONSE/);
 // Option-only media are valid, and matching link counts can share keys.
 await check({linkedItems:0,distinctMedia:1},{imageLinkCounts:'different'});
 await check({distinctMedia:1});
});
