// Offline tests for scripts/ff360-mfa.mjs with a fake supabase auth client. No network.
import test from 'node:test';
import assert from 'node:assert/strict';
import { loadState, startEnrollment, confirmEnrollment, cancelEnrollment, normalizeCode, message } from '../scripts/ff360-mfa.mjs';

function fakeAuth({ signedIn = true, factors = [], fail = {} } = {}) {
  const st = { factors: factors.map(f => ({ ...f })), level: 'aal1', unenrolled: [], verifyCodes: [] };
  const err = k => (fail[k] ? { message: fail[k] } : null);
  const auth = {
    async getSession() { return { data: { session: signedIn ? { user: { id: 'u1' } } : null }, error: null }; },
    mfa: {
      async listFactors() { return { data: { all: st.factors }, error: err('list') }; },
      async getAuthenticatorAssuranceLevel() { return { data: { currentLevel: st.level, nextLevel: st.factors.some(f => f.status === 'verified') ? 'aal2' : 'aal1' }, error: null }; },
      async unenroll({ factorId }) { if (fail.unenroll) return { error: { message: 'x' } }; st.unenrolled.push(factorId); st.factors = st.factors.filter(f => f.id !== factorId); return { error: null }; },
      async enroll(p) { if (fail.enroll) return { data: null, error: { message: 'x' } }; assert.equal(p.factorType, 'totp'); assert.equal(p.issuer, 'Fresh Fries 360'); const f = { id: 'f' + (st.factors.length + 1), factor_type: 'totp', status: 'unverified', friendly_name: p.friendlyName }; st.factors.push(f); return { data: { id: f.id, totp: { qr_code: fail.qr || 'data:image/svg+xml;utf-8,<svg/>', secret: 'FAKESECRET', uri: 'otpauth://x' } }, error: null }; },
      async challengeAndVerify({ factorId, code }) { st.verifyCodes.push(code); if (code !== '123456') return { error: { message: 'Invalid TOTP code entered' } }; st.factors.find(f => f.id === factorId).status = 'verified'; st.level = 'aal2'; return { data: {}, error: null }; }
    }
  };
  return { auth, st };
}

test('signed-out user sees a sign-in request and nothing is called', async () => {
  const { auth } = fakeAuth({ signedIn: false });
  assert.deepEqual(await loadState(auth), { signedIn: false, factors: [], currentLevel: null, nextLevel: null });
  await assert.rejects(startEnrollment(auth), { code: 'AUTH_REQUIRED' });
});

test('enrollment: abandoned attempts are removed, QR + secret returned, correct code verifies to aal2', async () => {
  const { auth, st } = fakeAuth({ factors: [{ id: 'old', factor_type: 'totp', status: 'unverified' }, { id: 'p', factor_type: 'phone', status: 'unverified' }] });
  const e = await startEnrollment(auth, { deviceName: '  هاتف الكاشير  ' });
  assert.deepEqual(st.unenrolled, ['old'], 'only the abandoned TOTP attempt is removed');
  assert.match(e.qr, /^data:image\/svg\+xml/); assert.equal(e.secret, 'FAKESECRET');
  assert.match(st.factors.at(-1).friendly_name, /^هاتف الكاشير \d{4}-\d{2}-\d{2}$/);
  await assert.rejects(confirmEnrollment(auth, e.factorId, '654321'), { code: 'WRONG_CODE' });
  const after = await confirmEnrollment(auth, e.factorId, '١٢٣ ٤٥٦'); // Arabic-Indic digits with a space
  assert.equal(after.currentLevel, 'aal2');
  assert.deepEqual(st.verifyCodes, ['654321', '123456']);
  await assert.rejects(startEnrollment(auth), { code: 'ALREADY_ENROLLED' });
});

test('codes are validated before any server call', async () => {
  const { auth, st } = fakeAuth();
  for (const bad of ['', '12345', '1234567', 'abcdef', null]) await assert.rejects(confirmEnrollment(auth, 'f1', bad), { code: 'INVALID_CODE' });
  assert.equal(st.verifyCodes.length, 0);
  assert.equal(normalizeCode('12-34 56'), '123456');
  assert.equal(normalizeCode('۱۲۳۴۵۶'), '123456');
});

test('a verified factor cannot be removed from this page; an unfinished one can', async () => {
  const { auth, st } = fakeAuth({ factors: [{ id: 'v', factor_type: 'totp', status: 'verified' }, { id: 'u', factor_type: 'totp', status: 'unverified' }] });
  await assert.rejects(cancelEnrollment(auth, 'v'), { code: 'VERIFIED_FACTOR_LOCKED' });
  await cancelEnrollment(auth, 'u');
  assert.deepEqual(st.unenrolled, ['u']);
  await assert.rejects(cancelEnrollment(auth, 'nope'), { code: 'INVALID_FACTOR' });
});

test('server failures and unexpected QR payloads fail closed with Arabic messages', async () => {
  await assert.rejects(startEnrollment(fakeAuth({ fail: { enroll: true } }).auth), { code: 'ENROLL_FAILED' });
  await assert.rejects(startEnrollment(fakeAuth({ fail: { qr: 'javascript:alert(1)' } }).auth), { code: 'ENROLL_FAILED' });
  await assert.rejects(startEnrollment(fakeAuth({ factors: [{ id: 'o', factor_type: 'totp', status: 'unverified' }], fail: { unenroll: true } }).auth), { code: 'CLEANUP_FAILED' });
  await assert.rejects(loadState(fakeAuth({ fail: { list: 'x' } }).auth), { code: 'FACTORS_UNAVAILABLE' });
  assert.match(message({ code: 'WRONG_CODE' }), /الرمز/);
  assert.match(message(new Error('boom')), /لم يتغير شيء/);
});
