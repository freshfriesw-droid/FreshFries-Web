// Offline tests for scripts/ff360-mfa.mjs with a fake supabase auth client. No network.
import test from 'node:test';
import assert from 'node:assert/strict';
import { loadState, startEnrollment, confirmEnrollment, cancelEnrollment, normalizeCode, message, sessionIdentity, sameIdentity } from '../scripts/ff360-mfa.mjs';

const tok = (sid) => 'h.' + Buffer.from(JSON.stringify({ session_id: sid })).toString('base64url') + '.s';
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
  assert.match(st.factors.at(-1).friendly_name, /^هاتف الكاشير \d{4}-\d{2}-\d{2}$/);
  await assert.rejects(confirmEnrollment(auth, e.factorId, '654321', U1), { code: 'WRONG_CODE' });
  const after = await confirmEnrollment(auth, e.factorId, '١٢٣ ٤٥٦', U1); // Arabic-Indic digits with a space
  assert.equal(after.currentLevel, 'aal2');
  assert.deepEqual(st.verifyCodes, ['654321', '123456']);
  await assert.rejects(startEnrollment(auth, { expect: U1 }), { code: 'ALREADY_ENROLLED' });
});

test('an unfinished registration is never deleted automatically: PENDING_EXISTS, then explicit replace', async () => {
  const { auth, st } = fakeAuth({ factors: [{ id: 'old', factor_type: 'totp', status: 'unverified' }] });
  await assert.rejects(startEnrollment(auth, { expect: U1 }), { code: 'PENDING_EXISTS' });
  assert.deepEqual(st.unenrolled, [], 'nothing removed without the user choosing to');
  const e = await startEnrollment(auth, { expect: U1, replaceUnverified: true });
  assert.deepEqual(st.unenrolled, ['old']);
  assert.notEqual(e.factorId, 'old');
});

test('replace: server must confirm the same user; a factor already removed elsewhere is fine; verified is locked', async () => {
  const other = fakeAuth({ factors: [{ id: 'old', factor_type: 'totp', status: 'unverified' }], serverUser: 'u2' });
  await assert.rejects(startEnrollment(other.auth, { expect: U1, replaceUnverified: true }), { code: 'USER_CHANGED' });
  assert.deepEqual(other.st.unenrolled, [], 'no deletion when the server reports another user');
  const raced = fakeAuth({ factors: [{ id: 'old', factor_type: 'totp', status: 'unverified' }] });
  const realList = raced.auth.mfa.listFactors; let calls = 0;
  raced.auth.mfa.listFactors = async () => { calls += 1; if (calls === 2) raced.st.factors = []; return realList(); }; // another tab removed it
  await startEnrollment(raced.auth, { expect: U1, replaceUnverified: true });
  assert.deepEqual(raced.st.unenrolled, [], 'already gone: not deleted twice, enrollment continues');
  const locked = fakeAuth({ factors: [{ id: 'v', factor_type: 'totp', status: 'verified' }, { id: 'u', factor_type: 'totp', status: 'unverified' }] });
  await assert.rejects(cancelEnrollment(locked.auth, 'v', U1), { code: 'VERIFIED_FACTOR_LOCKED' });
  await cancelEnrollment(locked.auth, 'u', U1);
  assert.deepEqual(locked.st.unenrolled, ['u']);
  await assert.rejects(cancelEnrollment(locked.auth, 'nope', U1), { code: 'INVALID_FACTOR' });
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
  c.st.hooks.afterEnroll = () => { c.st.session = { user: { id: 'u2' }, access_token: tok('s5') }; };
  await assert.rejects(startEnrollment(c.auth, { expect: U1 }), { code: 'USER_CHANGED' });
  const d = fakeAuth({ factors: [{ id: 'u', factor_type: 'totp', status: 'unverified' }] });
  d.st.session = { user: { id: 'u2' }, access_token: tok('s5') };
  await assert.rejects(confirmEnrollment(d.auth, 'u', '123456', U1), { code: 'USER_CHANGED' });
  await assert.rejects(cancelEnrollment(d.auth, 'u', U1), { code: 'USER_CHANGED' });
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
  await assert.rejects(startEnrollment(fakeAuth({ factors: [{ id: 'o', factor_type: 'totp', status: 'unverified' }], fail: { unenroll: true } }).auth, { expect: U1, replaceUnverified: true }), { code: 'CLEANUP_FAILED' });
  await assert.rejects(loadState(fakeAuth({ fail: { list: 'x' } }).auth), { code: 'FACTORS_UNAVAILABLE' });
  assert.match(message({ code: 'WRONG_CODE' }), /الرمز/);
  assert.match(message({ code: 'USER_CHANGED' }), /تغيّر الحساب/);
  assert.match(message({ code: 'PENDING_EXISTS' }), /غير مكتملة/);
  assert.match(message(new Error('boom')), /لم يتغير شيء/);
});
