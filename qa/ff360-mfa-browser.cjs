// Chromium check of account/mfa.html with the real pinned supabase-js and a simulated auth server.
// Synthetic only: every request is answered by Playwright routes; nothing reaches a real service.
// Usage: node qa/ff360-mfa-browser.cjs PATH_TO_supabase-js@2.48.1/dist/umd/supabase.js
const { chromium } = require('playwright');
const fs = require('fs'), path = require('path'), crypto = require('crypto');
const assert = require('assert/strict');
const root = path.join(__dirname, '..');
const lib = fs.readFileSync(process.argv[2]);
const SITE = 'https://freshfriesz.com', API = 'https://api.freshfriesz.com';
const CDN = 'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.48.1/dist/umd/supabase.js';
const b64 = o => Buffer.from(JSON.stringify(o)).toString('base64url');
const now = Math.floor(Date.now() / 1000);
const jwt = aal => `${b64({ alg: 'HS256', typ: 'JWT' })}.${b64({ sub: 'u1', aal, amr: [{ method: 'password', timestamp: now }], exp: now + 3600, session_id: 's1', role: 'authenticated' })}.sig`;
const user = factors => ({ id: 'u1', aud: 'authenticated', role: 'authenticated', email: 'qa@example.invalid', factors, app_metadata: {}, user_metadata: {}, created_at: '2026-12-01T00:00:00Z' });

async function run({ tamper = false } = {}) {
  const browser = await chromium.launch(process.env.PW_CHANNEL ? { channel: process.env.PW_CHANNEL } : {});
  const context = await browser.newContext({ serviceWorkers: 'block' });
  const factors = []; const calls = []; const csp = [];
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
      calls.push(req.method() + ' ' + url.pathname);
      const cors = { 'access-control-allow-origin': SITE, 'access-control-allow-headers': '*', 'access-control-allow-methods': 'GET,POST,DELETE' };
      if (req.method() === 'OPTIONS') return route.fulfill({ status: 204, headers: cors });
      const json = (status, body) => route.fulfill({ status, headers: cors, contentType: 'application/json', body: JSON.stringify(body) });
      if (url.pathname === '/auth/v1/user') return json(200, user(factors));
      if (url.pathname === '/auth/v1/factors' && req.method() === 'POST') {
        const f = { id: 'fac-' + (factors.length + 1), factor_type: 'totp', status: 'unverified', friendly_name: JSON.parse(req.postData()).friendly_name, created_at: '2026-12-10T00:00:00Z', updated_at: '2026-12-10T00:00:00Z' };
        factors.push(f);
        return json(200, { id: f.id, type: 'totp', friendly_name: f.friendly_name, totp: { qr_code: 'data:image/svg+xml;utf-8,<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>', secret: 'QAFAKESECRET', uri: 'otpauth://totp/qa' } });
      }
      let m;
      if ((m = url.pathname.match(/^\/auth\/v1\/factors\/([^/]+)\/challenge$/))) return json(200, { id: 'ch-1', type: 'totp', expires_at: now + 300 });
      if ((m = url.pathname.match(/^\/auth\/v1\/factors\/([^/]+)\/verify$/))) {
        if (JSON.parse(req.postData()).code !== '246810') return json(422, { code: 'mfa_verification_failed', msg: 'Invalid TOTP code entered', error_code: 'mfa_verification_failed' });
        factors.find(f => f.id === m[1]).status = 'verified';
        return json(200, { access_token: jwt('aal2'), token_type: 'bearer', expires_in: 3600, expires_at: now + 3600, refresh_token: 'r2', user: user(factors) });
      }
      if ((m = url.pathname.match(/^\/auth\/v1\/factors\/([^/]+)$/)) && req.method() === 'DELETE') { factors.splice(factors.findIndex(f => f.id === m[1]), 1); return json(200, { id: m[1] }); }
      return json(404, {});
    }
    return route.abort();
  });
  const page = await context.newPage();
  const errors = [];
  page.on('pageerror', e => errors.push(String(e)));
  page.on('console', m => { if (/Content Security Policy|Refused to/i.test(m.text())) csp.push(m.text()); });
  await page.addInitScript(([key, value]) => { if (!localStorage.getItem(key)) localStorage.setItem(key, value); },
    ['freshfries-v38-pilot-session', JSON.stringify({ access_token: jwt('aal1'), token_type: 'bearer', expires_in: 3600, expires_at: now + 3600, refresh_token: 'r1', user: user([]) })]);
  await page.goto(SITE + '/account/mfa.html');
  const status = page.locator('#status');
  if (tamper) {
    await page.waitForFunction(() => /تعذر تحميل مكتبة الدخول/.test(document.getElementById('status').textContent));
    await browser.close();
    return { calls };
  }
  await page.locator('#begin').waitFor({ state: 'visible' });
  await page.fill('#device', 'هاتف QA');
  await page.click('#begin');
  await page.locator('#verify').waitFor({ state: 'visible' });
  assert.match(await page.getAttribute('#qr', 'src'), /^data:image\/svg\+xml/);
  assert.equal(await page.textContent('#secret'), 'QAFAKESECRET');
  await page.fill('#code', '111111'); await page.click('#confirm');
  await page.waitForFunction(() => /غير صحيح/.test(document.getElementById('status').textContent));
  await page.fill('#code', '٢٤٦٨١٠'); await page.click('#confirm');
  await page.locator('#enrolled').waitFor({ state: 'visible' });
  assert.equal(await page.textContent('#level'), 'محققة بعاملين');
  assert.equal(await page.textContent('#secret'), '', 'the enrollment secret is cleared after success');
  const stored = JSON.parse(await page.evaluate(() => localStorage.getItem('freshfries-v38-pilot-session')));
  assert.equal(JSON.parse(Buffer.from(stored.access_token.split('.')[1], 'base64url')).aal, 'aal2', 'the shared LUXE session now carries aal2');
  await page.reload();
  await page.locator('#enrolled').waitFor({ state: 'visible' });
  assert.ok(await page.locator('#begin').isHidden());
  assert.deepEqual(errors, []); assert.deepEqual(csp, []);
  await browser.close();
  return { calls, status: await Promise.resolve('ok') };
}

(async () => {
  const ok = await run();
  assert.ok(ok.calls.includes('POST /auth/v1/factors') && ok.calls.some(c => /verify$/.test(c)));
  const tampered = await run({ tamper: true });
  assert.ok(!tampered.calls.some(c => c.startsWith('POST')), 'a tampered library is blocked by SRI before any auth call');
  console.log('PASS MFA enrollment page in Chromium: SRI-pinned library, shared session upgraded to aal2, wrong code refused, secret cleared, no CSP violations; tampered library blocked');
})().catch(e => { console.error(e); process.exit(1); });
