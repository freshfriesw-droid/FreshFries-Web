// Reused audited backend browser handoff (FreshFries-Backend PR66, exact source below).
// Integration contract for the LUXE management UI, not installed there yet.
// Invoke synchronously in the owner's click handler with the current session's token getter.
const ORIGIN='https://freshfriesz.com',PREFIX='/api/google/oauth/',SCOPE='https://www.googleapis.com/auth/business.manage',HASH=/^[A-Za-z0-9_-]{43}$/;
const fail=code=>Object.assign(new Error(code),{code});
// Same-origin POST must preserve the browser-generated Origin header.
// Never send the referrer path or allow cross-origin transport.
const allowedErrors=new Set(['AUTH_REQUIRED','FORBIDDEN','PREPARE_ORIGIN_DENIED','PREPARE_AUTH_CHECK_FAILED','OWNER_MISMATCH','SESSION_CHANGED','EXTERNAL_GATE_CLOSED','CONNECTION_DISABLED','OAUTH_UNAVAILABLE','OAUTH_BUSY','NOT_CONNECTED','REAUTHORIZATION_REQUIRED','REFRESH_FAILED','INVALID_TOKEN_RESPONSE','METHOD_NOT_ALLOWED','INVALID_REQUEST','OAUTH_REQUEST_FAILED','MENU_PROVIDER_DENIED','MENU_PROVIDER_UNAVAILABLE','MENU_RESPONSE_INVALID','MENU_RESOURCE_MISMATCH','MENU_INELIGIBLE','MENU_PREVIEW_STALE','MENU_PLAN_CHANGED','MENU_MEDIA_INVENTORY_INCOMPLETE','MENU_REQUEST_BUDGET','MENU_WRITE_DENIED','NOT_FOUND']);
async function checkedResponse(res){
 if(!res.ok){let code='OAUTH_REQUEST_FAILED';try{const v=await res.json();if(allowedErrors.has(v?.error))code=v.error;}catch{}throw fail(code);}
 try{return await res.json();}catch{throw fail('INVALID_RESPONSE');}
}
function checkedUrl(value){const u=new URL(value);const p=u.searchParams;if(u.origin!=='https://accounts.google.com'||u.pathname!=='/o/oauth2/v2/auth'||u.username||u.password||u.hash||[...p.keys()].length!==9)throw fail('INVALID_RESPONSE');const fixed={redirect_uri:ORIGIN+PREFIX+'callback',response_type:'code',scope:SCOPE,access_type:'offline',prompt:'consent',code_challenge_method:'S256'};if(Object.entries(fixed).some(([k,v])=>p.getAll(k).length!==1||p.get(k)!==v)||['state','code_challenge'].some(k=>p.getAll(k).length!==1||!HASH.test(p.get(k)??''))||p.getAll('client_id').length!==1||!p.get('client_id'))throw fail('INVALID_RESPONSE');return {url:u.href,state:p.get('state')};}
export function beginOAuthPopup({getAccessToken,signal,win=globalThis.window,fetcher=globalThis.fetch,timeoutMs=300000}){
 if(typeof getAccessToken!=='function'||win?.location?.origin!==ORIGIN||typeof fetcher!=='function'||signal?.aborted)throw fail('CONFIG_REQUIRED');
 const popup=win.open('about:blank','_blank','popup,width=520,height=700');if(!popup)throw fail('POPUP_BLOCKED');
 const controller=new AbortController();let expected=null,settled=false,finishing=false,timer=null,resolve,reject;const done=new Promise((a,b)=>{resolve=a;reject=b;});
 function finish(error){if(settled)return;settled=true;controller.abort();if(timer!==null)win.clearTimeout(timer);win.removeEventListener('message',message);signal?.removeEventListener('abort',aborted);expected=null;try{popup.close();}catch{}error?reject(error):resolve({connected:true});}
 function aborted(){finish(fail('SESSION_CHANGED'));}
 async function post(action,body){if(settled)throw fail('SESSION_CHANGED');const token=await getAccessToken();if(settled||typeof token!=='string'||token.length>16384||!/^[-\w]+\.[-\w]+\.[-\w]+$/.test(token))throw fail('AUTH_REQUIRED');const res=await fetcher(ORIGIN+PREFIX+action,{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+token},body:JSON.stringify(body),credentials:'omit',redirect:'error',cache:'no-store',referrerPolicy:'strict-origin',mode:'same-origin',signal:controller.signal});return checkedResponse(res);}
 function message(event){if(settled||finishing||!expected||event.origin!==ORIGIN||event.source!==popup)return;const d=event.data;if(!d||d.type!=='ff360-google-oauth'||d.state!==expected)return;const fields=Object.keys(d);let input;if(fields.length===3&&Object.hasOwn(d,'code')&&typeof d.code==='string'&&d.code.length>0&&d.code.length<=4096&&!/\s/.test(d.code))input={state:expected,code:d.code};else if(fields.length===3&&d.error==='access_denied')input={state:expected,error:'access_denied'};else return;finishing=true;void post('finish',input).then(r=>{if(input.error==='access_denied'||r?.connected!==true||Object.keys(r).length!==1)throw fail('INVALID_RESPONSE');finish();}).catch(()=>finish(fail('OAUTH_REQUEST_FAILED')));}
 win.addEventListener('message',message);signal?.addEventListener('abort',aborted,{once:true});timer=win.setTimeout(()=>finish(fail('OAUTH_TIMEOUT')),Math.min(Math.max(timeoutMs,1),300000));
 void post('start',{}).then(r=>{if(settled)return;if(!r||Object.keys(r).length!==1)throw fail('INVALID_RESPONSE');const p=checkedUrl(r.authorizationUrl);expected=p.state;if(popup.closed)throw fail('POPUP_CLOSED');popup.location.replace(p.url);}).catch(()=>finish(fail('OAUTH_REQUEST_FAILED')));
 return done;
}


// Mirror the existing audit limits. Distinct media include option-only
// links, while linkedItems counts only top-level items with photos.
function validInventory(r){
 return r.menus<=30&&r.sections<=200*r.menus&&
  r.items<=Math.min(5000,1000*r.sections)&&r.options<=Math.min(10000,100*r.items)&&
  r.linkedItems<=r.items&&(!r.linkedItems||r.distinctMedia>0)&&
  r.distinctMedia<=100*(r.linkedItems+r.options);
}
function consistentAudit(branches,comparison){
 for(const [i,row] of branches.entries()){
  if(!validInventory(row))return false;
  const counts=['menus','sections','items','options','linkedItems','distinctMedia'];
  if(branches.slice(0,i).some(other=>other.sha256===row.sha256&&counts.some(k=>other[k]!==row[k])))return false;
  if(!comparison||!i)continue;
  const source=branches[0],verdict=comparison[i-1];
  if(verdict.content==='not_comparable')continue;
  if(row.sha256===source.sha256&&(verdict.content!=='match'||verdict.imageLinkCounts!=='match'))return false;
  if(verdict.content==='match'&&['menus','sections','items','options'].some(k=>source[k]!==row[k]))return false;
  if(verdict.imageLinkCounts==='match'&&source.linkedItems!==row.linkedItems)return false;
 }
 return true;
}

/** Fixed first-party transport for preparation, health and status.
 * Authorization is always checked by the server; never store or display the bearer.
 */
export function createOAuthClient({getAccessToken,current,fetcher=globalThis.fetch,origin=globalThis.location?.origin,signal}){
 if(origin!==ORIGIN||typeof getAccessToken!=='function'||typeof current!=='function'||typeof fetcher!=='function')throw fail('CONFIG_REQUIRED');
 const check=()=>{if(!current()||signal?.aborted)throw fail('SESSION_CHANGED');};
 async function json(action,body){
  check();
  const options={cache:'no-store',credentials:'omit',redirect:'error',referrerPolicy:'strict-origin',mode:'same-origin',signal,headers:{Accept:'application/json'}};
  if(action!=='health'&&action!=='readiness'){
   const token=await getAccessToken();check();
   if(typeof token!=='string'||token.length>16384||!/^[-\w]+\.[-\w]+\.[-\w]+$/.test(token))throw fail('AUTH_REQUIRED');
   options.method='POST';options.headers['Content-Type']='application/json';options.headers.Authorization='Bearer '+token;options.body=JSON.stringify(body);
  }
  const r=await fetcher(ORIGIN+PREFIX+action,options);check();
  if(action==='readiness'){let v;try{v=await r.json();}catch{throw fail('INVALID_RESPONSE');}check();const stages=['ready','vault_key_format','runtime_crypto','owner_format','client_id_format','client_secret_format','auth_key_format','runtime_initialization'];if(!v||typeof v!=='object'||Array.isArray(v)||Object.keys(v).length!==2||!stages.includes(v.stage)||typeof v.ready!=='boolean'||v.ready!==(v.stage==='ready')||r.status!==(v.ready?200:503))throw fail('INVALID_RESPONSE');return {ready:v.ready,stage:v.stage};}
  const v=await checkedResponse(r);check();if(!v||typeof v!=='object'||Array.isArray(v))throw fail('INVALID_RESPONSE');return v;
 }
 return {
  async health(){const v=await json('health');if(Object.keys(v).length!==2||v.service!=='ff360-oauth'||typeof v.configuredForActivation!=='boolean')throw fail('INVALID_RESPONSE');return {serverEnabled:v.configuredForActivation};},
  async readiness(){return json('readiness');},
  async stop(confirmed){if(confirmed!==true)throw fail('CONFIRM_REQUIRED');const v=await json('stop',{});if(Object.keys(v).length!==1||v.stopped!==true)throw fail('INVALID_RESPONSE');return {stopped:true};},
  async prepare(confirmed){if(confirmed!==true)throw fail('CONFIRM_REQUIRED');const v=await json('prepare',{confirm:'prepare_google_oauth'});if(Object.keys(v).length!==1||v.prepared!==true)throw fail('INVALID_RESPONSE');return {prepared:true};},
  async menuAudit(comparison=false){if(typeof comparison!=='boolean')throw fail('INVALID_REQUEST');const v=await json('menu-audit',comparison?{comparison:'d168'}:{}),fields=['branch','menus','sections','items','options','linkedItems','distinctMedia','sha256'];
   if(Object.keys(v).length!==(comparison?3:2)||v.mode!=='read_only'||!Array.isArray(v.branches)||v.branches.length!==3||v.branches.some((r,i)=>!r||typeof r!=='object'||Object.keys(r).length!==fields.length||fields.some(k=>!Object.hasOwn(r,k))||r.branch!==['cairo','sam_mall','khamseen'][i]||fields.slice(1,-1).some(k=>!Number.isSafeInteger(r[k])||r[k]<0)||! /^[a-f0-9]{64}$/.test(r.sha256)))throw fail('INVALID_RESPONSE');
   if(comparison){const states=new Set(['match','different','not_comparable']);if(!Array.isArray(v.comparison)||v.comparison.length!==2||v.comparison.some((r,i)=>!r||typeof r!=='object'||Array.isArray(r)||Object.keys(r).length!==3||r.branch!==['sam_mall','khamseen'][i]||!states.has(r.content)||!states.has(r.imageLinkCounts)||(r.content==='match'?r.imageLinkCounts==='not_comparable':r.imageLinkCounts!=='not_comparable')))throw fail('INVALID_RESPONSE');}
   if(!consistentAudit(v.branches,comparison?v.comparison:null))throw fail('INVALID_RESPONSE');
   return v;
  },
  async menuCopyPreview(request){
   // Take a plain snapshot before token retrieval. Validate, send and check
   // the same values even if the caller changes branches while awaiting auth.
   if(!request||typeof request!=='object'||Array.isArray(request))throw fail('INVALID_REQUEST');
   const input={...request};
   const exact=(v,keys)=>v&&typeof v==='object'&&!Array.isArray(v)&&Object.keys(v).length===keys.length&&keys.every(k=>Object.hasOwn(v,k));
   const uuid=v=>typeof v==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(v);
   const count=v=>Number.isSafeInteger(v)&&v>=0&&v<=4000;
   if(!['sam_mall','khamseen'].includes(input?.target)||!(['start','status'].includes(input.action)&&exact(input,['target','action'])||input.action==='advance'&&exact(input,['target','action','scanId','revision'])&&uuid(input.scanId)&&Number.isSafeInteger(input.revision)&&input.revision>=0&&input.revision<10000))throw fail('INVALID_REQUEST');
   const v=await json('menu-copy-preview',input),complete=v.phase==='complete',keys=['mode','target','scanId','revision','phase','sourcePhotos','targetPhotos','checkedPhotos'];
   if(complete)keys.push('result','missingPhotos','ambiguousPhotos','matchedPhotos');
   if(!exact(v,keys)||v.mode!=='preview_only'||v.target!==input.target||!uuid(v.scanId)||!['inventory','photos','verify_inventory','finalize','complete'].includes(v.phase)||!Number.isSafeInteger(v.revision)||v.revision<0||v.revision>=10000||input.action==='start'&&(v.revision!==0||v.phase!=='inventory')||input.action==='advance'&&v.revision!==input.revision+1||input.action==='advance'&&v.scanId!==input.scanId||![v.sourcePhotos,v.targetPhotos,v.checkedPhotos].every(count)||v.sourcePhotos>2000||v.targetPhotos>2000||v.checkedPhotos>v.sourcePhotos+v.targetPhotos||complete&&(!['different','unchanged','blocked_media'].includes(v.result)||![v.missingPhotos,v.ambiguousPhotos,v.matchedPhotos].every(count)||v.checkedPhotos!==v.sourcePhotos+v.targetPhotos))throw fail('INVALID_RESPONSE');
   const total=v.sourcePhotos+v.targetPhotos;
   if((v.phase==='inventory'&&v.checkedPhotos!==0)||
      (input.action==='start'&&v.targetPhotos!==0)||
      (['verify_inventory','finalize'].includes(v.phase)&&v.checkedPhotos!==total))throw fail('INVALID_RESPONSE');
   if(complete){
    // Counts are distinct keys. Several source photos may share a target,
    // but an ambiguous hash needs at least two targets of its own.
    const unresolved=v.missingPhotos+v.ambiguousPhotos;
    if((v.result==='blocked_media')!==(unresolved>0)||
       unresolved+v.matchedPhotos>v.sourcePhotos||
       v.matchedPhotos+(v.ambiguousPhotos?2:0)>v.targetPhotos)throw fail('INVALID_RESPONSE');
   }
   return v;
  },
  async status(){const v=await json('status',{});if(Object.keys(v).length!==1||!['disconnected','connected','stopped','reauthorize','revoke_pending'].includes(v.state))throw fail('INVALID_RESPONSE');return {state:v.state};}
 };
}
