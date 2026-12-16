// Offline tests for scripts/ff360-mfa.mjs with a fake supabase auth client. No network.
import test from 'node:test';
import assert from 'node:assert/strict';
import * as mfa from '../scripts/ff360-mfa.mjs';
const { loadState, startEnrollment, confirmEnrollment, normalizeCode, message, sessionIdentity, sameIdentity } = mfa;

// Supabase access tokens always carry `sub`; the fixtures do too (missing sub is refused).
const tok = (sid, sub = 'u1') => 'h.' + Buffer.from(JSON.stringify({ sub, session_id: sid })).toString('base64url') + '.s';
const U1 = { userId: 'u1', sessionId: 's1' };

function fakeAuth({ signedIn = true, factors = [], fail = {}, serverUser = 'u1' } = {}) {
  const st = { factors: factors.map(f => ({ ...f })), level: 'aal1', unenrolled: [], verifyCodes: [], session: signedIn ? { user: { id: 'u1' }, access_token: tok('s1') } : null, serverUser, hooks: {} };
  const err = k => (fail[k] ? { message: fail[k] } : null);
  const auth = {
    async getSession() { return { data: { session: st.session }, error: null }; },
    async getUser() { return st.serverUser ? { data: { user: { id: st.serverUser } }, error: null } : { data: { user: null }, error: { message: 'no' } }; },
    mfa: {
      async listFactors() { return { data: { all: st.factors }, error: err('list') }; },
      async getAuthenticatorAssuranceLevel() { return { data: { currentLevel: st.level, nextLevel: st.factors.some(f => f.status === 'verified') ? 'aal2' : 'aal1' }, error: null }; },
      async unenroll({ factorId }) {
        if (fail.unenroll) return { error: { message: 'x' } };
        if (!st.factors.some(f => f.id === factorId)) return { error: { status: 404, message: 'Factor not found' } };
        st.unenrolled.push(factorId); st.factors = st.factors.filter(f => f.id !== factorId); return { error: null };
      },
      async enroll(p) {
        if (fail.enroll) return { data: null, error: { message: 'x' } };
        assert.equal(p.factorType, 'totp'); assert.equal(p.issuer, 'Fresh Fries 360');
        const f = { id: 'f' + (st.factors.length + st.unenrolled.length + 1), factor_type: 'totp', status: 'unverified', friendly_name: p.friendlyName };
        st.factors.push(f);
        st.hooks.afterEnroll?.();
        return { data: { id: f.id, totp: { qr_code: fail.qr || 'data:image/svg+xml;utf-8,<svg/>', secret: 'FAKESECRET', uri: 'otpauth://x' } }, error: null };
      },
      async challengeAndVerify({ factorId, code }) {
        st.verifyCodes.push(code);
        const f = st.factors.find(x => x.id === factorId);
        if (!f) return { error: { status: 404, message: 'Factor not found' } };
        if (code !== '123456') return { error: { message: 'Invalid TOTP code entered' } };
        f.status = 'verified'; st.level = 'aal2'; return { data: {}, error: null };
      }
    }
  };
  return { auth, st };
}

test('identity: user id plus session id claim; signed-out user gets AUTH_REQUIRED and nothing is called', async () => {
  assert.deepEqual(sessionIdentity({ user: { id: 'u1' }, access_token: tok('s9') }), { userId: 'u1', sessionId: 's9' });
  assert.equal(sessionIdentity(null), null);
  assert.ok(sameIdentity(U1, { ...U1 })); assert.ok(!sameIdentity(U1, { userId: 'u1', sessionId: 's2' })); assert.ok(!sameIdentity(null, null));
  const { auth, st } = fakeAuth({ signedIn: false });
  assert.deepEqual(await loadState(auth), { signedIn: false, identity: null, factors: [], currentLevel: null, nextLevel: null });
  await assert.rejects(startEnrollment(auth, { expect: U1 }), { code: 'AUTH_REQUIRED' });
  assert.equal(st.factors.length, 0);
});

test('enrollment: QR + secret returned for the bound identity, correct code verifies to aal2', async () => {
  const { auth, st } = fakeAuth({ factors: [{ id: 'p', factor_type: 'phone', status: 'unverified' }] });
  const e = await startEnrollment(auth, { deviceName: '  هاتف الكاشير  ', expect: U1 });
  assert.deepEqual(st.unenrolled, [], 'non-TOTP factors are never touched');
  assert.match(e.qr, /^data:image\/svg\+xml/); assert.equal(e.secret, 'FAKESECRET'); assert.deepEqual(e.identity, U1);
  assert.match(st.factors.at(-1).friendly_name, /^هاتف الكاشير \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/);
  await assert.rejects(confirmEnrollment(auth, e.factorId, '654321', U1), { code: 'WRONG_CODE' });
  const after = await confirmEnrollment(auth, e.factorId, '١٢٣ ٤٥٦', U1); // Arabic-Indic digits with a space
  assert.equal(after.currentLevel, 'aal2');
  assert.deepEqual(st.verifyCodes, ['654321', '123456']);
  await assert.rejects(startEnrollment(auth, { expect: U1 }), { code: 'ALREADY_ENROLLED' });
});

test('no factor is ever deleted from the browser: PENDING_EXISTS, then a new attempt alongside', async () => {
  const { auth, st } = fakeAuth({ factors: [{ id: 'old', factor_type: 'totp', status: 'unverified' }] });
  await assert.rejects(startEnrollment(auth, { expect: U1 }), { code: 'PENDING_EXISTS' });
  const e = await startEnrollment(auth, { expect: U1, alongsideUnverified: true });
  assert.notEqual(e.factorId, 'old');
  assert.deepEqual(st.factors.map(f => f.id).includes('old'), true, 'the unfinished attempt is left in place');
  assert.deepEqual(st.unenrolled, []);
  for (const name of ['cancelEnrollment', 'unenrollUnverified', 'replaceUnverified']) assert.equal(name in mfa, false, name + ' is not exported');
  // The option that used to delete is ignored now: it never removes anything.
  await assert.rejects(startEnrollment(auth, { expect: U1, replaceUnverified: true }), { code: 'PENDING_EXISTS' });
  assert.deepEqual(st.unenrolled, []);
});

test('cross-device: an older attempt verified elsewhere wins; this one never deletes or verifies', async () => {
  // Verified on another device after this page started its new attempt (between enroll and return).
  const a = fakeAuth({ factors: [{ id: 'old', factor_type: 'totp', status: 'unverified' }] });
  a.st.hooks.afterEnroll = () => { a.st.factors.find(f => f.id === 'old').status = 'verified'; };
  await assert.rejects(startEnrollment(a.auth, { expect: U1, alongsideUnverified: true }), { code: 'ALREADY_ENROLLED' });
  assert.deepEqual(a.st.unenrolled, []);
  // Verified on another device while this page shows its QR: confirm stops before verify.
  const b = fakeAuth({ factors: [{ id: 'old', factor_type: 'totp', status: 'unverified' }] });
  const e = await startEnrollment(b.auth, { expect: U1, alongsideUnverified: true });
  b.st.factors.find(f => f.id === 'old').status = 'verified';
  await assert.rejects(confirmEnrollment(b.auth, e.factorId, '123456', U1), { code: 'ALREADY_ENROLLED' });
  assert.deepEqual(b.st.verifyCodes, [], 'verify not called'); assert.deepEqual(b.st.unenrolled, []);
  assert.equal(b.st.factors.filter(f => f.status === 'verified').length, 1, 'exactly one verified factor');
});

test('identity change: stale expect is refused before any call; sign-out during enroll withholds the secret', async () => {
  const a = fakeAuth();
  await assert.rejects(startEnrollment(a.auth, { expect: { userId: 'u2', sessionId: 's1' } }), { code: 'USER_CHANGED' });
  await assert.rejects(startEnrollment(a.auth, { expect: { userId: 'u1', sessionId: 'old' } }), { code: 'USER_CHANGED' });
  await assert.rejects(startEnrollment(a.auth, {}), { code: 'USER_CHANGED' });
  assert.equal(a.st.factors.length, 0);
  const b = fakeAuth();
  b.st.hooks.afterEnroll = () => { b.st.session = null; };
  await assert.rejects(startEnrollment(b.auth, { expect: U1 }), { code: 'AUTH_REQUIRED' });
  const c = fakeAuth();
  c.st.hooks.afterEnroll = () => { c.st.session = { user: { id: 'u2' }, access_token: tok('s5', 'u2') }; };
  await assert.rejects(startEnrollment(c.auth, { expect: U1 }), { code: 'USER_CHANGED' });
  const d = fakeAuth({ factors: [{ id: 'u', factor_type: 'totp', status: 'unverified' }] });
  d.st.session = { user: { id: 'u2' }, access_token: tok('s5', 'u2') };
  await assert.rejects(confirmEnrollment(d.auth, 'u', '123456', U1), { code: 'USER_CHANGED' });
  assert.deepEqual(d.st.verifyCodes, []); assert.deepEqual(d.st.unenrolled, []);
});

test('codes are validated before any server call; a factor removed by another tab reports INVALID_FACTOR', async () => {
  const { auth, st } = fakeAuth({ factors: [{ id: 'f1', factor_type: 'totp', status: 'unverified' }] });
  for (const bad of ['', '12345', '1234567', 'abcdef', null]) await assert.rejects(confirmEnrollment(auth, 'f1', bad, U1), { code: 'INVALID_CODE' });
  assert.equal(st.verifyCodes.length, 0);
  assert.equal(normalizeCode('12-34 56'), '123456');
  assert.equal(normalizeCode('۱۲۳۴۵۶'), '123456');
  st.factors = [];
  await assert.rejects(confirmEnrollment(auth, 'f1', '123456', U1), { code: 'INVALID_FACTOR' });
});

test('server failures and unexpected QR payloads fail closed with Arabic messages', async () => {
  await assert.rejects(startEnrollment(fakeAuth({ fail: { enroll: true } }).auth, { expect: U1 }), { code: 'ENROLL_FAILED' });
  await assert.rejects(startEnrollment(fakeAuth({ fail: { qr: 'javascript:alert(1)' } }).auth, { expect: U1 }), { code: 'ENROLL_FAILED' });
  await assert.rejects(loadState(fakeAuth({ fail: { list: 'x' } }).auth), { code: 'FACTORS_UNAVAILABLE' });
  assert.match(message({ code: 'WRONG_CODE' }), /الرمز/);
  assert.match(message({ code: 'USER_CHANGED' }), /تغيّر الحساب/);
  assert.match(message({ code: 'PENDING_EXISTS' }), /غير مكتملة/);
  assert.match(message(new Error('boom')), /لم يتغير شيء/);
});

const rawTok = claims => 'h.' + Buffer.from(JSON.stringify(claims)).toString('base64url') + '.s';

test('malformed or incomplete session tokens are refused, never an empty identity', async () => {
  const user = { id: 'u1' };
  for (const access_token of ['garbage', 'a.b.c', rawTok({}), rawTok({ session_id: '' }), rawTok({ session_id: 7 }),
    rawTok({ session_id: 'bad id!' }), rawTok({ session_id: 's1', sub: 'u2' }),
    rawTok({ session_id: 's1' }), rawTok({ session_id: 's1', sub: null }), rawTok({ session_id: 's1', sub: '' }), undefined]) {
    assert.throws(() => sessionIdentity({ user, access_token }), { code: 'INVALID_SESSION' }, String(access_token));
  }
  assert.deepEqual(sessionIdentity({ user, access_token: rawTok({ session_id: 's1', sub: 'u1' }) }), U1);
  const { auth, st } = fakeAuth();
  st.session = { user, access_token: rawTok({ sub: 'u1' }) };
  await assert.rejects(loadState(auth), { code: 'INVALID_SESSION' });
  await assert.rejects(startEnrollment(auth, { expect: U1 }), { code: 'INVALID_SESSION' });
  assert.equal(st.factors.length, 0, 'nothing enrolled');
  assert.equal(message({ code: 'INVALID_SESSION' }).includes('سجّل الدخول'), true);
});

test('a session change while state is loading is refused (same user, new session)', async () => {
  const { auth, st } = fakeAuth();
  const list = auth.mfa.listFactors;
  auth.mfa.listFactors = async () => { st.session = { user: { id: 'u1' }, access_token: tok('s2') }; return list(); };
  await assert.rejects(loadState(auth), { code: 'USER_CHANGED' });
  await assert.rejects(startEnrollment(auth, { expect: U1 }), { code: 'USER_CHANGED' });
  assert.equal(st.factors.length, 0);
});

test('stale completion: a session change right before enroll stops it; no factor created', async () => {
  const { auth, st } = fakeAuth({ factors: [{ id: 'old1', factor_type: 'totp', status: 'unverified' }] });
  let enrolled = 0; const enroll = auth.mfa.enroll;
  auth.mfa.enroll = async p => { enrolled++; return enroll(p); };
  const getSession = auth.getSession; let reads = 0;
  // loadState reads the session twice; the switch lands on the third read (right before enroll).
  auth.getSession = async () => { if (++reads === 3) st.session = { user: { id: 'u1' }, access_token: tok('s2') }; return getSession(); };
  await assert.rejects(startEnrollment(auth, { expect: U1, alongsideUnverified: true }), { code: 'USER_CHANGED' });
  assert.equal(enrolled, 0, 'no factor created');
  assert.deepEqual(st.unenrolled, []);
});

test('verify under one session that ends in another session is not shown as success', async () => {
  const { auth, st } = fakeAuth();
  const e = await startEnrollment(auth, { expect: U1 });
  const verify = auth.mfa.challengeAndVerify;
  auth.mfa.challengeAndVerify = async a => { const r = await verify(a); st.session = { user: { id: 'u1' }, access_token: tok('s2') }; return r; };
  await assert.rejects(confirmEnrollment(auth, e.factorId, '123456', U1), { code: 'SESSION_CHANGED_AFTER_VERIFY' });
  // Another user after verify: USER_CHANGED.
  const b = fakeAuth(); const e2 = await startEnrollment(b.auth, { expect: U1 });
  const v2 = b.auth.mfa.challengeAndVerify;
  b.auth.mfa.challengeAndVerify = async a => { const r = await v2(a); b.st.session = { user: { id: 'u2' }, access_token: tok('s1', 'u2') }; return r; };
  await assert.rejects(confirmEnrollment(b.auth, e2.factorId, '123456', U1), { code: 'USER_CHANGED' });
  // A session change while confirm re-reads the state: refused before verify is called.
  const c = fakeAuth(); const e3 = await startEnrollment(c.auth, { expect: U1 });
  let n = 0;
  c.auth.mfa.getAuthenticatorAssuranceLevel = (orig => async () => { const r = await orig(); if (++n === 1) c.st.session = { user: { id: 'u1' }, access_token: tok('s3') }; return r; })(c.auth.mfa.getAuthenticatorAssuranceLevel);
  await assert.rejects(confirmEnrollment(c.auth, e3.factorId, '123456', U1), { code: 'USER_CHANGED' });
  assert.deepEqual(c.st.verifyCodes, [], 'verify never called');
});

test('a factor with an unknown status blocks a new attempt and is never touched', async () => {
  const { auth, st } = fakeAuth({ factors: [{ id: 'q', factor_type: 'totp', status: 'pending_review' }] });
  const s = await loadState(auth);
  assert.equal(s.factors[0].status, 'unknown');
  await assert.rejects(startEnrollment(auth, { expect: U1, alongsideUnverified: true }), { code: 'FACTOR_STATE_UNKNOWN' });
  assert.deepEqual(st.unenrolled, []);
  assert.equal(st.factors.length, 1);
});
