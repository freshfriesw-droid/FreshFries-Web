// Chromium check of account/mfa.html with the real pinned supabase-js and a simulated auth server.
// Synthetic only: every request is answered by Playwright routes; nothing reaches a real service.
// Usage: node qa/ff360-mfa-browser.cjs PATH_TO_supabase-js@2.48.1/dist/umd/supabase.js
const { chromium } = require('playwright');
const fs = require('fs'), path = require('path');
const assert = require('assert/strict');
const root = path.join(__dirname, '..');
const lib = fs.readFileSync(process.argv[2]);
const SITE = 'https://freshfriesz.com', API = 'https://api.freshfriesz.com';
const CDN = 'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.48.1/dist/umd/supabase.js';
const KEY = 'freshfries-v38-pilot-session';
const b64 = o => Buffer.from(JSON.stringify(o)).toString('base64url');
const now = Math.floor(Date.now() / 1000);
const jwt = (sub, sid, aal) => `${b64({ alg: 'HS256', typ: 'JWT' })}.${b64({ sub, aal, amr: [{ method: 'password', timestamp: now }], exp: now + 3600, session_id: sid, role: 'authenticated' })}.sig`;
const claims = t => { try { return JSON.parse(Buffer.from(String(t).split('.')[1] || '', 'base64url')); } catch { return {}; } };
const SECRET = { u1: 'QAFAKESECRETONE', u2: 'QAFAKESECRETTWO' };

async function run({ tamper = false, scenario } = {}) {
  const browser = await chromium.launch(process.env.PW_CHANNEL ? { channel: process.env.PW_CHANNEL } : {});
  const context = await browser.newContext({ serviceWorkers: 'block' });
  const users = { u1: [], u2: [] }; const calls = []; const csp = []; const errors = []; const gates = {}; let seq = 0; let userReads = 0; let verifyHeld = false;
  const user = id => ({ id, aud: 'authenticated', role: 'authenticated', email: id + '@example.invalid', factors: users[id], app_metadata: {}, user_metadata: {}, created_at: '2026-12-01T00:00:00Z' });
  const session = (id, sid, aal = 'aal1') => ({ access_token: jwt(id, sid, aal), token_type: 'bearer', expires_in: 3600, expires_at: now + 3600, refresh_token: 'r-' + sid, user: user(id) });
  const hold = name => { let release; gates[name] = new Promise(r => { release = r; }); return () => { delete gates[name]; release(); }; };
  await context.route('**/*', async route => {
    const req = route.request(), url = new URL(req.url());
    if (req.url() === CDN) return route.fulfill({ status: 200, contentType: 'application/javascript', headers: { 'access-control-allow-origin': '*' }, body: tamper ? Buffer.concat([lib, Buffer.from('\n//x')]) : lib });
    if (url.origin === SITE) {
      const file = path.join(root, decodeURIComponent(url.pathname));
      if (!file.startsWith(root) || !fs.existsSync(file)) return route.fulfill({ status: 404, body: '' });
      const type = file.endsWith('.html') ? 'text/html' : file.endsWith('.css') ? 'text/css' : 'text/javascript';
      return route.fulfill({ status: 200, contentType: type, body: fs.readFileSync(file) });
    }
    if (url.origin === API) {
      const cors = { 'access-control-allow-origin': SITE, 'access-control-allow-headers': '*', 'access-control-allow-methods': 'GET,POST,DELETE' };
      if (req.method() === 'OPTIONS') return route.fulfill({ status: 204, headers: cors });
      calls.push(req.method() + ' ' + url.pathname);
      const json = (status, body) => route.fulfill({ status, headers: cors, contentType: 'application/json', body: JSON.stringify(body) }).catch(() => {});
      const sub = claims((req.headers().authorization || '').replace(/^Bearer /, '')).sub;
      const factors = users[sub];
      if (!factors) return json(401, { msg: 'invalid token' });
      if (url.pathname === '/auth/v1/user') {
        userReads += 1;
        if (gates.userAt && userReads >= gates.userAt.from) await gates.userAt.p;
        return json(200, user(sub));
      }
      if (url.pathname === '/auth/v1/factors' && req.method() === 'POST') {
        if (gates.enroll) await gates.enroll;
        const f = { id: 'fac-' + sub + '-' + (++seq), factor_type: 'totp', status: 'unverified', friendly_name: JSON.parse(req.postData()).friendly_name, created_at: '2026-12-10T00:00:00Z', updated_at: '2026-12-10T00:00:00Z' };
        factors.push(f);
        return json(200, { id: f.id, type: 'totp', friendly_name: f.friendly_name, totp: { qr_code: 'data:image/svg+xml;utf-8,<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>', secret: SECRET[sub], uri: 'otpauth://totp/qa' } });
      }
      let m;
      const missing = () => json(404, { code: 'mfa_factor_not_found', error_code: 'mfa_factor_not_found', msg: 'Factor not found' });
      if ((m = url.pathname.match(/^\/auth\/v1\/factors\/([^/]+)\/challenge$/))) return factors.some(f => f.id === m[1]) ? json(200, { id: 'ch-1', type: 'totp', expires_at: now + 300 }) : missing();
      if ((m = url.pathname.match(/^\/auth\/v1\/factors\/([^/]+)\/verify$/))) {
        if (gates.verify) { verifyHeld = true; await gates.verify; }
        const f = factors.find(x => x.id === m[1]);
        if (!f) return missing();
        if (JSON.parse(req.postData()).code !== '246810') return json(422, { code: 'mfa_verification_failed', msg: 'Invalid TOTP code entered', error_code: 'mfa_verification_failed' });
        f.status = 'verified';
        return json(200, { ...session(sub, gates.verifySid || claims(req.headers().authorization.slice(7)).session_id, 'aal2') });
      }
      if ((m = url.pathname.match(/^\/auth\/v1\/factors\/([^/]+)$/)) && req.method() === 'DELETE') {
        const i = factors.findIndex(f => f.id === m[1]);
        if (i < 0) return missing();
        factors.splice(i, 1); return json(200, { id: m[1] });
      }
      return json(404, {});
    }
    return route.abort();
  });
  const open = async ({ noEvents = false } = {}) => {
    const page = await context.newPage();
    // Test harness only: drop auth events and storage/visibility listeners, so the page must
    // react to errors by itself and not because an event happened to arrive.
    if (noEvents) await page.addInitScript(() => {
      let lib;
      Object.defineProperty(window, 'supabase', { configurable: true, set(v) { lib = v; }, get() {
        return lib && { ...lib, createClient: (...a) => { const c = lib.createClient(...a); c.auth.onAuthStateChange = () => ({ data: { subscription: { unsubscribe() {} } } }); return c; } };
      } });
      const add = EventTarget.prototype.addEventListener;
      EventTarget.prototype.addEventListener = function (type, ...rest) { if (['storage', 'pageshow', 'visibilitychange'].includes(type)) return; return add.call(this, type, ...rest); };
    });
    page.on('pageerror', e => errors.push(String(e)));
    page.on('console', msg => { if (/Content Security Policy|Refused to/i.test(msg.text())) csp.push(msg.text()); });
    await page.goto(SITE + '/account/mfa.html');
    return page;
  };
  const setSession = (page, value) => page.evaluate(([k, v]) => { if (v === null) localStorage.removeItem(k); else localStorage.setItem(k, v); }, [KEY, value === null ? null : JSON.stringify(value)]);
  // Playwright's wait-for-function helper re-evaluates its predicate from a string, which
  // the page's own CSP (no 'unsafe-eval') rightly refuses in Chrome. Poll with evaluate.
  const waitUntil = async (page, fn, arg, timeout = 10000) => {
    const end = Date.now() + timeout;
    for (;;) {
      if (await page.evaluate(fn, arg)) return;
      if (Date.now() > end) throw new Error('waitUntil timed out: ' + fn.toString().slice(0, 120));
      await new Promise(r => setTimeout(r, 50));
    }
  };
  const secretGone = page => waitUntil(page, () => document.getElementById('secret').textContent === '' && !document.getElementById('qr').hasAttribute('src') && document.getElementById('verify').hidden && document.getElementById('code').value === '');
  const statusMatches = (page, re) => waitUntil(page, r => new RegExp(r).test(document.getElementById('status').textContent), re.source);
  const toQr = async page => {
    await page.locator('#begin').waitFor({ state: 'visible' });
    await page.fill('#device', 'هاتف QA');
    await page.click('#begin');
    await page.locator('#verify').waitFor({ state: 'visible' });
  };
  // Seed the shared LUXE session once, before the first page loads.
  const seed = await context.newPage();
  await seed.goto(SITE + '/account/mfa.css');
  await setSession(seed, session('u1', 's1'));
  await seed.close();

  const result = { calls, scenario };
  if (tamper) {
    const page = await open();
    await statusMatches(page, /تعذر تحميل مكتبة الدخول/);
  } else if (scenario === 'happy') {
    const page = await open();
    await toQr(page);
    assert.match(await page.getAttribute('#qr', 'src'), /^data:image\/svg\+xml/);
    assert.equal(await page.textContent('#secret'), SECRET.u1);
    await page.fill('#code', '111111'); await page.click('#confirm');
    await statusMatches(page, /غير صحيح/);
    await page.fill('#code', '٢٤٦٨١٠'); await page.click('#confirm');
    await page.locator('#enrolled').waitFor({ state: 'visible' });
    assert.equal(await page.textContent('#level'), 'محققة بعاملين');
    assert.equal(await page.textContent('#secret'), '', 'the enrollment secret is cleared after success');
    const stored = JSON.parse(await page.evaluate(k => localStorage.getItem(k), KEY));
    assert.equal(claims(stored.access_token).aal, 'aal2', 'the shared LUXE session now carries aal2');
    await page.reload();
    await page.locator('#enrolled').waitFor({ state: 'visible' });
    assert.ok(await page.locator('#begin').isHidden());
  } else if (scenario === 'switch-account') {
    const a = await open(), b = await open();
    await toQr(a);
    await setSession(b, session('u2', 's2'));                       // another tab signs in as someone else
    await secretGone(a);
    await a.locator('#begin').waitFor({ state: 'visible' });        // page now shows u2's state
    assert.ok(!(await a.content()).includes(SECRET.u1), 'u1 secret no longer in the page');
    await toQr(a);
    assert.equal(await a.textContent('#secret'), SECRET.u2);
    assert.equal(users.u1.length, 1, 'u1 attempt left as is (not deleted by u2)');
  } else if (scenario === 'logout-during-start') {
    const a = await open(), b = await open();
    await a.locator('#begin').waitFor({ state: 'visible' });
    const release = hold('enroll');
    await a.click('#begin');
    await waitUntil(a, () => document.querySelector('#begin').disabled);
    await setSession(b, null);                                      // sign-out in another tab
    await statusMatches(a, /سجّل الدخول/);
    release();
    await a.waitForTimeout(500);
    assert.equal(await a.textContent('#secret'), '', 'stale enroll response is not shown');
    assert.ok(await a.locator('#verify').isHidden());
    assert.ok(!(await a.content()).includes(SECRET.u1));
    assert.match(await a.textContent('#status'), /سجّل الدخول/);
  } else if (scenario === 'logout-during-confirm') {
    const a = await open(), b = await open();
    await toQr(a);
    await a.fill('#code', '246810');
    const release = hold('verify');
    await a.click('#confirm');
    await waitUntil(a, () => document.querySelector('#confirm').disabled);
    await setSession(b, null);
    await secretGone(a);                                           // cleared synchronously, before the reply
    release();
    await a.waitForTimeout(500);
    assert.doesNotMatch(await a.textContent('#status'), /✅/, 'stale confirm result is not shown as success');
    assert.equal(await a.textContent('#secret'), '');
  } else if (scenario === 'overlapping-tabs') {
    // Tab A shows a QR; tab B starts a second attempt next to it (nothing deleted). A verifies
    // first; B's confirm then stops with ALREADY_ENROLLED before any verify call.
    const a = await open();
    await toQr(a);
    const b = await open();
    await b.locator('#begin').waitFor({ state: 'visible' });
    await b.click('#begin');
    await b.locator('#resume').waitFor({ state: 'visible' });
    await b.click('#restart');
    await b.locator('#verify').waitFor({ state: 'visible' });
    assert.equal(users.u1.length, 2, 'two unfinished attempts side by side');
    await a.fill('#code', '246810'); await a.click('#confirm');
    await a.locator('#enrolled').waitFor({ state: 'visible' });
    const verifies = calls.filter(c => /verify$/.test(c)).length;
    await b.fill('#code', '246810'); await b.click('#confirm');
    await statusMatches(b, /مسجّل لهذا الحساب/);
    await secretGone(b);
    assert.equal(calls.filter(c => /verify$/.test(c)).length, verifies, 'B never verified a second factor');
    assert.equal(users.u1.filter(f => f.status === 'verified').length, 1);
    await b.click('#cancel').catch(() => {});
  } else if (scenario === 'signed-out-no-loop') {
    const a = await open();
    await setSession(a, null);
    await statusMatches(a, /سجّل الدخول/);
    await a.evaluate(() => { window.__m = 0; new MutationObserver(l => { window.__m += l.length; }).observe(document.getElementById('status'), { childList: true, characterData: true, subtree: true }); });
    await a.waitForTimeout(1500);
    const mutations = await a.evaluate(() => window.__m);
    assert.ok(mutations <= 2, 'signed-out page is stable, not re-rendering in a loop (mutations=' + mutations + ')');
  } else if (scenario === 'session-change-after-verify-no-events') {
    // Verify answers with another session of the same user; no auth or storage event reaches
    // the page. The error must clear the QR, key and code at once, and success is never shown.
    const a = await open({ noEvents: true });
    await toQr(a);
    await a.evaluate(() => { const el = document.getElementById('status'); window.__seen = []; new MutationObserver(() => window.__seen.push({ t: el.textContent, secret: document.getElementById('secret').textContent, qr: document.getElementById('qr').hasAttribute('src'), verifyHidden: document.getElementById('verify').hidden })).observe(el, { childList: true, characterData: true, subtree: true }); });
    gates.verifySid = 's2';
    await a.fill('#code', '246810'); await a.click('#confirm');
    // The error may be replaced quickly by a re-render of the actual state: read the record.
    await waitUntil(a, () => window.__seen.some(x => /تغيّرت الجلسة أثناء التحقق/.test(x.t)));
    await a.waitForTimeout(300);
    const seen = await a.evaluate(() => window.__seen);
    const shown = seen.find(x => /تغيّرت الجلسة أثناء التحقق/.test(x.t));
    assert.ok(shown.secret === '' && !shown.qr && shown.verifyHidden, 'cleared before the error was shown: ' + JSON.stringify(shown));
    await secretGone(a);
    assert.ok(!seen.some(x => /✅/.test(x.t)), 'success never written');
    assert.ok(!(await a.content()).includes(SECRET.u1), 'secret no longer in the page');
  } else if (scenario === 'logout-after-verify') {
    // Verify succeeds; the sign-out lands while the page re-reads its state afterwards.
    const a = await open(), b = await open();
    await toQr(a);
    await a.fill('#code', '246810');
    const release = hold('verify');
    await a.click('#confirm');
    for (let i = 0; i < 250 && !verifyHeld; i++) await a.waitForTimeout(20);
    assert.ok(verifyHeld, 'verify request is in flight');
    // After verify: one user read inside confirmEnrollment, then one in the page's render().
    // Hold the second, so the sign-out lands while render() awaits the server.
    let open2; gates.userAt = { from: userReads + 2, p: new Promise(r => { open2 = r; }) };
    release();
    for (let i = 0; i < 100 && userReads < gates.userAt.from; i++) await a.waitForTimeout(20);
    // Record every status text from here on: a success written even briefly is a failure.
    await a.evaluate(() => { const el = document.getElementById('status'); window.__seen = []; new MutationObserver(() => window.__seen.push(el.textContent)).observe(el, { childList: true, characterData: true, subtree: true }); });
    await setSession(b, null);
    await statusMatches(a, /سجّل الدخول/);
    delete gates.userAt; open2();
    await a.waitForTimeout(500);
    const seen = await a.evaluate(() => window.__seen);
    assert.ok(!seen.some(t => /✅/.test(t)), 'success is never written after the session ended: ' + JSON.stringify(seen));
    assert.equal(await a.textContent('#secret'), '');
  }
  assert.deepEqual(errors, []); assert.deepEqual(csp, []);
  assert.ok(!calls.some(c => c.startsWith('DELETE')), 'the page never deletes a factor');
  await browser.close();
  return result;
}

(async () => {
  for (const scenario of (process.env.FF360_MFA_ONLY ? [process.env.FF360_MFA_ONLY] : ['happy', 'switch-account', 'logout-during-start', 'logout-during-confirm', 'overlapping-tabs', 'signed-out-no-loop', 'logout-after-verify', 'session-change-after-verify-no-events'])) {
    const r = await run({ scenario });
    console.log('ok   ' + scenario);
    if (scenario === 'happy') assert.ok(r.calls.includes('POST /auth/v1/factors') && r.calls.some(c => /verify$/.test(c)));
  }
  const tampered = await run({ tamper: true });
  assert.ok(!tampered.calls.some(c => c.startsWith('POST')), 'a tampered library is blocked by SRI before any auth call');
  console.log('PASS MFA enrollment page in Chromium: SRI-pinned library, aal2 upgrade, wrong code refused, secret cleared; identity-bound lifecycle (account switch, sign-out during start/confirm/after verify, session change after verify with no events, overlapping tabs with cross-device verify, stable signed-out page); never deletes a factor; no CSP violations; tampered library blocked');
})().catch(e => { console.error(e); process.exit(1); });
