// A05 / FIX-14: execute the real checked-in Edge handler with isolated adapters.
// No Deno server, production credentials, network, real accounts or database writes.
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { webcrypto, createHash } from 'node:crypto';
import { runInNewContext } from 'node:vm';
import assert from 'node:assert/strict';
import test from 'node:test';

const file = new URL('../supabase/functions/ff61-employees/index.ts', import.meta.url);
const source = readFileSync(file, 'utf8');
const imports = /^import \{ (serve|createClient) \} from "[^"\r\n]+";\r?$/gm;
assert.equal([...source.matchAll(imports)].length, 2, 'expected only the two explicit adapter imports');
const executable = stripTypeScriptTypes(source.replace(imports, ''), {mode:'strip'});
const origin = 'https://qa.invalid';
const appId = '00000000-0000-4000-8000-000000000001';
const actor = '00000000-0000-4000-8000-000000000002';
const newUser = '00000000-0000-4000-8000-000000000003';
const branch = '00000000-0000-4000-8000-000000000004';
const plain = x => JSON.parse(JSON.stringify(x));
const digest = s => createHash('sha256').update(s).digest('hex');
const applicant = {
  full_name:'اسم  تجريبي', email:null, phone:'700000000',
  qualification:'اختبار', address:'عنوان اصطناعي', age_years:'25',
  marital_status:'prefer_not_say', requested_role:'cashier',
  experience_years:'', applicant_message:'', privacy_agreement:true
};
const approvedInput = {
  application_id:appId, role:'cashier', branch_id:branch,
  password:'a'.repeat(8), phone_ownership_verified:true,
  desk:'cairo_first', reason:'قرار اختبار معزول'
};

function fixture({permission=true, session=true, captcha=true}={}) {
  let handler, row;
  const calls = {insert:[], create:[], decision:[], rates:[], captcha:[], unexpected:[]};
  const unexpected = name => {calls.unexpected.push(name); throw new Error('unexpected adapter call');};
  const admin = {
    rpc: async (name,args) => {
      if(name==='ff62_claim_public_request'){calls.rates.push(plain(args));return {data:true,error:null};}
      if(name==='ff61_can_act')return {data:permission,error:null};
      if(name==='ff_a05_approve_application'){
        calls.decision.push(plain(args));
        assert.equal(args.p_application,appId);
        assert.equal(args.p_actor,actor);
        assert.equal(args.p_auth_user,newUser);
        row.status='approved';row.approved_user_id=newUser;
        row.approved_role=args.p_role;row.decision_reason=args.p_reason;
        return {data:{desk:args.p_desk},error:null};
      }
      return unexpected(name);
    },
    from: name => {
      if(name!=='ff61_employee_applications')return unexpected(name);
      return {
        insert: async value => {
          calls.insert.push(plain(value));
          row={id:appId,status:'pending',decision_reason:null,approved_role:null,...plain(value)};
          return {error:null};
        },
        select: columns => ({
          eq: (field,value) => {
            const found = row && row[field]===value;
            const result = () => ({data:found?Object.fromEntries(columns.split(',').map(k=>[k,row[k]??null])):null,error:null});
            return {maybeSingle:async()=>result(),single:async()=>result()};
          }
        })
      };
    },
    auth:{
      getUser:async()=>({data:{user:{id:actor}},error:null}),
      admin:{
        createUser:async value=>{calls.create.push(plain(value));return {data:{user:{id:newUser}},error:null};},
        deleteUser:async()=>unexpected('deleteUser')
      }
    }
  };
  const env = {
    SUPABASE_URL:origin, SUPABASE_SERVICE_ROLE_KEY:'fixture-admin',
    SUPABASE_ANON_KEY:'fixture-public', FF61_ALLOWED_ORIGINS:origin,
    FF62_TURNSTILE_SECRET:'fixture-captcha', FF62_RATE_SALT:'fixture-rate'
  };
  runInNewContext(executable,{
    serve:fn=>{assert.equal(handler,undefined);handler=fn;},
    createClient:(_url,key)=>key===env.SUPABASE_SERVICE_ROLE_KEY?admin:
      key===env.SUPABASE_ANON_KEY?{rpc:async name=>name==='ff_step12_session_valid'?{data:session,error:null}:unexpected(name)}:unexpected('client'),
    Deno:{env:{get:name=>env[name]}},crypto:webcrypto,TextEncoder,
    Request,Response,URLSearchParams,AbortSignal,
    fetch:async (url,options)=>{
      if(url!=='https://challenges.cloudflare.com/turnstile/v0/siteverify')return unexpected('external fetch');
      calls.captcha.push(options.body.get('response'));
      return new Response(JSON.stringify({success:captcha&&options.body.get('response')==='fixture-token'}),{status:200});
    }
  },{filename:'ff61-employees/index.ts'});
  assert.equal(typeof handler,'function');
  async function send(body,{auth=false,requestOrigin=origin}={}){
    const headers={'origin':requestOrigin,'content-type':'application/json'};
    if(auth)headers.authorization='Bearer '+ 'x'.repeat(40);
    const res=await handler(new Request(origin+'/functions/v1/ff61-employees',{method:'POST',headers,body:JSON.stringify(body)}));
    assert.deepEqual(calls.unexpected,[]);
    return {status:res.status,body:await res.json()};
  }
  async function submit(overrides={},token='fixture-token'){
    return send({action:'submit',application:{...applicant,...overrides},captcha_token:token});
  }
  return {calls,send,submit};
}

test('single word and whitespace-only names are denied before any insert, rate or account operation',async()=>{
  for(const name of ['اختبار','   ',' اختبار   ']){
    const f=fixture(),r=await f.submit({full_name:name});
    assert.equal(r.status,400);
    assert.match(r.body.error,/الاسم|اسمك/);
    assert.equal(f.calls.insert.length,0);
    assert.equal(f.calls.rates.length,0);
    assert.equal(f.calls.captcha.length,0);
    assert.equal(f.calls.create.length,0);
  }
});

test('two-word submission stores only pending application and hashed receipt; tracking is restricted',async()=>{
  const f=fixture(),r=await f.submit();
  assert.equal(r.status,201);
  assert.equal(r.body.ok,true);
  assert.match(r.body.application_id,/^[a-f0-9]{64}$/);
  assert.equal(f.calls.insert.length,1);
  assert.equal(f.calls.insert[0].full_name,'اسم تجريبي');
  assert.equal(f.calls.insert[0].tracking_token_hash,digest(r.body.application_id));
  assert.equal(JSON.stringify(f.calls.insert).includes(r.body.application_id),false);
  assert.equal(f.calls.create.length,0);
  assert.equal(f.calls.decision.length,0);
  const t=await f.send({action:'status',application_id:r.body.application_id});
  assert.equal(t.status,200);
  assert.equal(t.body.status,'pending');
  assert.deepEqual(Object.keys(t.body).sort(),['approved_role','decided_at','decision_reason','ok','status','submitted_at'].sort());
  assert.equal(f.calls.create.length,0);
  assert.equal((await f.send({action:'status',application_id:'f'.repeat(64)})).status,404);
});

test('privacy, CAPTCHA and unapproved origins deny submission without accounts or rows',async()=>{
  const f=fixture();
  assert.equal((await f.submit({privacy_agreement:false})).status,400);
  assert.equal((await f.submit({},'')).status,400);
  assert.equal((await f.submit({},'bad-token')).status,400);
  assert.equal((await f.send({action:'submit',application:applicant},{requestOrigin:'https://other.invalid'})).status,403);
  assert.equal(f.calls.insert.length,0);
  assert.equal(f.calls.create.length,0);
});

test('approval requires current authenticated session and approval capability',async()=>{
  for(const [options,auth,status] of [[{},false,401],[{session:false},true,401],[{permission:false},true,400]]){
    const f=fixture(options);
    assert.equal((await f.submit()).status,201);
    assert.equal((await f.send({action:'approve',...approvedInput},{auth})).status,status);
    assert.equal(f.calls.create.length,0);
    assert.equal(f.calls.decision.length,0);
  }
});

test('invalid approved role, branch, password or phone verification cannot create an account',async()=>{
  const f=fixture();
  assert.equal((await f.submit()).status,201);
  for(const override of [{role:'unknown'},{branch_id:''},{password:'a'.repeat(7)},{phone_ownership_verified:false}]){
    const r=await f.send({action:'approve',...approvedInput,...override},{auth:true});
    assert.equal(r.status,400);
  }
  assert.equal(f.calls.create.length,0);
  assert.equal(f.calls.decision.length,0);
});

test('only explicit authorized approval creates the fixture account and passes exact role/branch/desk',async()=>{
  const f=fixture(),submission=await f.submit();
  assert.equal(submission.status,201);
  assert.equal(f.calls.create.length,0);
  const r=await f.send({action:'approve',...approvedInput},{auth:true});
  assert.equal(r.status,200);
  assert.equal(r.body.approved,true);
  assert.equal(f.calls.create.length,1);
  assert.equal(f.calls.decision.length,1);
  assert.equal(f.calls.decision[0].p_role,approvedInput.role);
  assert.equal(f.calls.decision[0].p_branch,approvedInput.branch_id);
  assert.equal(f.calls.decision[0].p_desk,approvedInput.desk);
  assert.equal(f.calls.decision[0].p_reason,approvedInput.reason);
  const t=await f.send({action:'status',application_id:submission.body.application_id});
  assert.equal(t.body.status,'approved');
  assert.equal(t.body.approved_role,'cashier');
  assert.equal((await f.send({action:'approve',...approvedInput},{auth:true})).status,409);
  assert.equal(f.calls.create.length,1);
});
