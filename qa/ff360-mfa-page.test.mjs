// Offline tests for scripts/ff360-mfa-page.mjs with a DOM double and a fake supabase client.
// No browser, no network. The fake client never delivers auth events and local storage keeps
// the old session, so these checks prove that clearing and invalidation do not depend on
// listener delivery.
import test from 'node:test';
import assert from 'node:assert/strict';

const tok = (sid, sub = 'u1') => 'h.' + Buffer.from(JSON.stringify({ sub, session_id: sid })).toString('base64url') + '.s';
const sess = (sid, sub = 'u1') => ({ user: { id: sub }, access_token: tok(sid, sub) });
const flush = async (n = 20) => { for (let i = 0; i < n; i++) await new Promise(r => setTimeout(r, 0)); };
const gate = () => { let open; const p = new Promise(r => { open = r; }); return { p, open }; };
let loads = 0;

async function mountPage() {
  const el = id => {
    const node = { id, hidden: id !== 'status', textContent: '', value: '', disabled: false, attrs: {}, onclick: null,
      dataset: id === 'ff360-mfa-config' ? { url: 'https://api.example.invalid', key: 'k', storage: 'qa-key' } : {},
      removeAttribute(a) { delete this.attrs[a]; }, hasAttribute(a) { return a in this.attrs; }, focus() {} };
    Object.defineProperty(node, 'src', { get() { return this.attrs.src; }, set(v) { this.attrs.src = String(v); } });
    return node;
  };
  const ids = ['ff360-mfa-config', 'status', 'enrolled', 'level', 'start', 'device', 'begin', 'resume', 'restart', 'keep', 'verify', 'qr', 'secret', 'code', 'confirm', 'cancel'];
  const nodes = Object.fromEntries(ids.map(id => [id, el(id)]));
  const buttons = ['begin', 'restart', 'keep', 'confirm', 'cancel'].map(id => nodes[id]);
  const st = { session: sess('s1'), factors: [], level: 'aal1', listeners: [], hold: {}, afterVerify: null, statuses: [] };
  const statusNode = nodes.status;
  let statusText = '';
  Object.defineProperty(statusNode, 'textContent', { get: () => statusText, set: v => { statusText = String(v); st.statuses.push({ text: statusText, secret: nodes.secret.textContent, qr: nodes.qr.hasAttribute('src'), verifyHidden: nodes.verify.hidden }); } });
  // A hold applies to the next call only (taken when the call starts).
  const waitHold = async k => { const g = st.hold[k]; if (g) { delete st.hold[k]; await g.p; } };
  const auth = {
    async getSession() { return { data: { session: st.session }, error: null }; },
    onAuthStateChange(cb) { st.listeners.push(cb); return { data: { subscription: { unsubscribe() {} } } }; },   // never called
    mfa: {
      async listFactors() { await waitHold('list'); return { data: { all: st.factors.map(f => ({ ...f })) }, error: null }; },
      async getAuthenticatorAssuranceLevel() { return { data: { currentLevel: st.level, nextLevel: 'aal1' }, error: null }; },
      async enroll(p) {
        await waitHold('enroll');
        const f = { id: 'f' + (st.factors.length + 1), factor_type: 'totp', status: 'unverified', friendly_name: p.friendlyName };
        st.factors.push(f);
        return { data: { id: f.id, totp: { qr_code: 'data:image/svg+xml;utf-8,<svg/>', secret: 'QAFAKESECRET', uri: 'otpauth://x' } }, error: null };
      },
      async challengeAndVerify({ factorId, code }) {
        const f = st.factors.find(x => x.id === factorId);
        if (!f) return { error: { status: 404, message: 'Factor not found' } };
        if (code !== '123456') return { error: { message: 'Invalid TOTP code entered' } };
        f.status = 'verified'; st.level = 'aal2';
        st.afterVerify?.();
        return { data: {}, error: null };
      }
    }
  };
  globalThis.document = {
    getElementById: id => nodes[id] || null,
    querySelectorAll: sel => (sel === 'button' ? buttons : []),
    addEventListener() {}, hidden: false
  };
  globalThis.window = { supabase: { createClient: () => ({ auth }) }, addEventListener() {} };
  const stored = JSON.stringify(sess('s1'));   // local storage keeps the first session throughout
  globalThis.localStorage = { getItem: () => stored };
  await import('../scripts/ff360-mfa-page.mjs?page=' + (++loads));
  await flush();
  return { nodes, buttons, st };
}

async function toQr({ nodes, st }) {
  assert.equal(nodes.start.hidden, false, 'start shown');
  nodes.begin.onclick();
  await flush();
  assert.equal(nodes.verify.hidden, false, 'verify form shown');
  assert.equal(nodes.secret.textContent, 'QAFAKESECRET');
  assert.ok(nodes.qr.hasAttribute('src'));
  assert.equal(st.factors.length, 1);
}
const cleared = nodes => nodes.secret.textContent === '' && !nodes.qr.hasAttribute('src') && nodes.verify.hidden && nodes.code.value === '';

test('session change after verify (same user, no event delivered): attempt cleared at once, no success', async () => {
  const page = await mountPage();
  const { nodes, st } = page;
  await toQr(page);
  nodes.code.value = '123456';
  st.afterVerify = () => { st.session = sess('s2'); };           // getSession now names s2; no listener fires
  await nodes.confirm.onclick();
  await flush();
  assert.match(nodes.status.textContent, /تغيّرت الجلسة أثناء التحقق/);
  assert.ok(cleared(nodes), 'QR, manual key, code and verify form cleared');
  const shown = st.statuses.find(s => /تغيّرت الجلسة أثناء التحقق/.test(s.text));
  assert.ok(shown && shown.secret === '' && !shown.qr && shown.verifyHidden, 'already cleared when the error was shown');
  assert.ok(!st.statuses.some(s => /✅/.test(s.text)), 'success never written');
  assert.equal(st.listeners.length, 1, 'listener registered but never delivered');
});

test('invalid session token before confirm: attempt cleared at once', async () => {
  const page = await mountPage();
  const { nodes, st } = page;
  await toQr(page);
  nodes.code.value = '123456';
  st.session = { user: { id: 'u1' }, access_token: 'h.' + Buffer.from(JSON.stringify({ session_id: 's1' })).toString('base64url') + '.s' };   // no subject
  await nodes.confirm.onclick();
  await flush();
  assert.match(nodes.status.textContent, /غير صالحة/);
  assert.ok(cleared(nodes), 'cleared on INVALID_SESSION');
  assert.equal(st.factors[0].status, 'unverified', 'nothing verified');
});

test('a stale step finishing during newer work does not enable the controls', async () => {
  const page = await mountPage();
  const { nodes, buttons, st } = page;
  const enrollGate = st.hold.enroll = gate();
  nodes.begin.onclick();                                          // generation g: enroll held
  await flush();
  assert.ok(buttons.every(b => b.disabled), 'busy while enrolling');
  const listGate = st.hold.list = gate();
  st.session = sess('s7');
  st.listeners[0]('SIGNED_IN', st.session);                       // generation g+1; render() queued
  await flush();                                                  // new render waits on listFactors
  enrollGate.open();
  await flush();                                                  // stale start finishes
  assert.ok(buttons.every(b => b.disabled), 'stale completion must not enable controls during newer work');
  assert.equal(nodes.secret.textContent, '', 'stale secret never shown');
  listGate.open();
  await flush();
  assert.ok(buttons.every(b => !b.disabled), 'controls enabled once the current work ends');
  assert.equal(nodes.start.hidden, false);
});
