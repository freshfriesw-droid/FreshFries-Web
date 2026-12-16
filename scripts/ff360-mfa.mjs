// FF360 audit S1 — two-factor (TOTP) enrollment, preparation only.
// This module lets a signed-in employee register and verify an authenticator app.
// It never enforces MFA: enforcement (aal2 required) stays a separate, owner-approved step
// after enrollment, login, emergency and recovery tests (V2.5 rule).
// `auth` is a supabase-js v2 auth client (injected so the logic is testable offline).

export const ISSUER = 'Fresh Fries 360';
const CODE = /^[0-9]{6}$/;
const fail = (code) => Object.assign(new Error(code), { code });

export function normalizeCode(input) {
  const digits = String(input ?? '').replace(/[\s-]/g, '')
    .replace(/[٠-٩]/g, d => String(d.charCodeAt(0) - 0x0660))   // Arabic-Indic digits
    .replace(/[۰-۹]/g, d => String(d.charCodeAt(0) - 0x06F0));  // Extended Arabic-Indic
  if (!CODE.test(digits)) throw fail('INVALID_CODE');
  return digits;
}

// Identity of the current browser session: user id plus the session id claim of the access
// token (stable across token refresh and the aal2 upgrade, different after sign-out/sign-in
// or account switch). No user -> null (signed out). A user whose token is malformed, has no
// usable session_id, or has no subject or names another one -> INVALID_SESSION: never an
// empty identity. Supabase access tokens always carry `sub`, so a missing one fails closed.
const SESSION_ID = /^[A-Za-z0-9-]{1,64}$/;
export function sessionIdentity(session) {
  const userId = session?.user?.id;
  if (!userId) return null;
  let claims;
  try {
    const part = String(session.access_token || '').split('.')[1] || '';
    const json = typeof atob === 'function'
      ? atob(part.replace(/-/g, '+').replace(/_/g, '/'))
      : Buffer.from(part, 'base64url').toString('utf8');
    claims = JSON.parse(json);
  } catch { throw fail('INVALID_SESSION'); }
  const sessionId = claims?.session_id;
  if (typeof sessionId !== 'string' || !SESSION_ID.test(sessionId)) throw fail('INVALID_SESSION');
  if (typeof claims.sub !== 'string' || claims.sub !== String(userId)) throw fail('INVALID_SESSION');
  return { userId: String(userId), sessionId };
}
// For listeners: an invalid session counts as "no usable identity".
export const identityOrNull = session => { try { return sessionIdentity(session); } catch { return null; } };
export const sameIdentity = (a, b) => !!a && !!b && a.userId === b.userId && a.sessionId === b.sessionId;

async function currentIdentity(auth) {
  const { data: s, error: se } = await auth.getSession();
  if (se) throw fail('SESSION_ERROR');
  return sessionIdentity(s?.session);
}
// Factor status as the server gave it; anything but verified/unverified is "unknown" and
// is treated as not deletable and not replaceable.
const statusOf = x => (x.status === 'verified' || x.status === 'unverified' ? x.status : 'unknown');

export async function loadState(auth) {
  const identity = await currentIdentity(auth);
  if (!identity) return { signedIn: false, identity: null, factors: [], currentLevel: null, nextLevel: null };
  const { data: f, error: fe } = await auth.mfa.listFactors();
  if (fe) throw fail('FACTORS_UNAVAILABLE');
  const { data: l, error: le } = await auth.mfa.getAuthenticatorAssuranceLevel();
  if (le) throw fail('LEVEL_UNAVAILABLE');
  const factors = (f?.all || []).filter(x => x.factor_type === 'totp')
    .map(x => ({ id: x.id, name: x.friendly_name || '', status: statusOf(x), created_at: x.created_at }));
  // The answers above belong to the identity read first only if it is still current.
  if (!sameIdentity(await currentIdentity(auth), identity)) throw fail('USER_CHANGED');
  return { signedIn: true, identity, userId: identity.userId, factors, currentLevel: l?.currentLevel ?? null, nextLevel: l?.nextLevel ?? null };
}

// Every state-changing call is bound to the identity the page showed (`expect`). The local
// session must still match it before the call, and the server's own view of the user must
// match before anything is deleted. A mismatch is USER_CHANGED and nothing is done.
async function boundState(auth, expect) {
  if (!expect?.userId) throw fail('USER_CHANGED');
  const state = await loadState(auth);
  if (!state.signedIn) throw fail('AUTH_REQUIRED');
  if (!sameIdentity(state.identity, expect)) throw fail('USER_CHANGED');
  return state;
}
// Cheap re-check of the local session right before a state-changing call.
async function assertBound(auth, expect) {
  if (!sameIdentity(await currentIdentity(auth).catch(() => null), expect)) throw fail('USER_CHANGED');
}
const notFound = e => e && (e.status === 404 || /not.?found/i.test(e.message || '') || e.code === 'mfa_factor_not_found');

// No factor is ever deleted or replaced from the browser. The auth API offers no atomic
// "delete only if still unverified" call, so a client-side check-then-delete can race a
// verification on another device. An unfinished (unverified) registration is inert: it
// cannot raise the session to aal2 without its code. Removing leftovers is a server-side
// matter that needs an approved atomic contract (not part of this package).
//
// An unfinished registration may be open in another tab or on another device, so by default
// the caller gets PENDING_EXISTS and must ask the user; with alongsideUnverified: true a new
// registration is started NEXT TO it (nothing is removed).
export async function startEnrollment(auth, { deviceName, expect, alongsideUnverified = false } = {}) {
  const state = await loadState(auth);
  if (!state.signedIn) throw fail('AUTH_REQUIRED');
  if (!sameIdentity(state.identity, expect)) throw fail('USER_CHANGED');
  if (state.factors.some(f => f.status === 'verified')) throw fail('ALREADY_ENROLLED');
  if (state.factors.some(f => f.status === 'unknown')) throw fail('FACTOR_STATE_UNKNOWN');
  if (state.factors.some(f => f.status === 'unverified') && !alongsideUnverified) throw fail('PENDING_EXISTS');
  const name = String(deviceName ?? '').trim().slice(0, 40) || 'هاتف';
  // Right before creating the factor, the same session must hold.
  await assertBound(auth, expect);
  // Friendly names must be unique per user; the time to the second keeps a new attempt
  // distinct from an unfinished one left in place.
  const stamp = new Date().toISOString().slice(0, 19).replace('T', ' ');
  const { data, error } = await auth.mfa.enroll({ factorType: 'totp', friendlyName: name + ' ' + stamp, issuer: ISSUER });
  if (error || !data?.id || !data?.totp?.qr_code || !data?.totp?.secret) throw fail('ENROLL_FAILED');
  if (!/^data:image\/svg\+xml[;,]/.test(data.totp.qr_code)) throw fail('ENROLL_FAILED');
  // The secret is only returned if the same session is still current after the call, and
  // only if no factor was verified meanwhile (e.g. an earlier attempt on another device).
  const after = await boundState(auth, expect);
  if (after.factors.some(f => f.status === 'verified')) throw fail('ALREADY_ENROLLED');
  return { factorId: data.id, qr: data.totp.qr_code, secret: data.totp.secret, identity: expect };
}

export async function confirmEnrollment(auth, factorId, code, expect) {
  if (typeof factorId !== 'string' || !factorId) throw fail('INVALID_FACTOR');
  const digits = normalizeCode(code);
  const before = await boundState(auth, expect);
  if (!before.factors.some(f => f.id === factorId && f.status === 'unverified')) throw fail('INVALID_FACTOR');
  // One authenticator per account: if another attempt was verified elsewhere, this one stops.
  if (before.factors.some(f => f.status === 'verified')) throw fail('ALREADY_ENROLLED');
  await assertBound(auth, expect);
  const { error } = await auth.mfa.challengeAndVerify({ factorId, code: digits });
  if (error) throw fail(notFound(error) ? 'INVALID_FACTOR' : /invalid|expired|mismatch/i.test(error.message || '') ? 'WRONG_CODE' : 'VERIFY_FAILED');
  // Success is shown only for the exact session that started: verify upgrades that session
  // to aal2 and keeps its session_id. Any other session (even the same user) is not success.
  const after = await loadState(auth).catch(e => { throw fail(e.code === 'USER_CHANGED' || e.code === 'INVALID_SESSION' ? 'SESSION_CHANGED_AFTER_VERIFY' : e.code); });
  if (!after.signedIn) throw fail('USER_CHANGED');
  if (!sameIdentity(after.identity, expect)) throw fail(after.userId === expect.userId ? 'SESSION_CHANGED_AFTER_VERIFY' : 'USER_CHANGED');
  if (!after.factors.some(f => f.id === factorId && f.status === 'verified') || after.currentLevel !== 'aal2') throw fail('VERIFY_NOT_CONFIRMED');
  return after;
}

export const MESSAGES = Object.freeze({
  AUTH_REQUIRED: 'سجّل الدخول إلى LUXE أولًا من هذا المتصفح، ثم افتح هذه الصفحة.',
  ALREADY_ENROLLED: 'التحقق الثنائي مسجّل لهذا الحساب.',
  INVALID_CODE: 'أدخل الرمز المكوّن من 6 أرقام كما يظهر في التطبيق.',
  WRONG_CODE: 'الرمز غير صحيح أو انتهت صلاحيته؛ أدخل الرمز الحالي.',
  VERIFY_FAILED: 'تعذر التحقق الآن؛ حاول مرة أخرى.',
  VERIFY_NOT_CONFIRMED: 'لم يؤكد الخادم التسجيل؛ أعد المحاولة.',
  ENROLL_FAILED: 'تعذر بدء التسجيل؛ حاول لاحقًا.',
  INVALID_FACTOR: 'محاولة التسجيل غير موجودة؛ ابدأ من جديد.',
  SESSION_ERROR: 'تعذر قراءة الجلسة؛ أعد تحميل الصفحة.',
  FACTORS_UNAVAILABLE: 'تعذر قراءة حالة التحقق الثنائي.',
  LEVEL_UNAVAILABLE: 'تعذر قراءة مستوى التحقق.',
  USER_CHANGED: 'تغيّر الحساب أو انتهت الجلسة في هذا المتصفح؛ أُغلقت محاولة التسجيل. ابدأ من جديد.',
  INVALID_SESSION: 'جلسة الدخول في هذا المتصفح غير صالحة؛ سجّل الدخول إلى LUXE من جديد.',
  FACTOR_STATE_UNKNOWN: 'حالة عامل تحقق مسجّل غير معروفة؛ لم يتغير شيء. راجع المدير.',
  SESSION_CHANGED_AFTER_VERIFY: 'تغيّرت الجلسة أثناء التحقق، فلا يمكن تأكيد النتيجة هنا. أعد تحميل الصفحة لمعرفة الحالة الفعلية.',
  PENDING_EXISTS: 'توجد محاولة تسجيل غير مكتملة لهذا الحساب، قد تكون مفتوحة في نافذة أو جهاز آخر. لا تُحذف من هنا، ولا تصلح للدخول دون رمزها. يمكنك إكمالها هناك، أو بدء تسجيل جديد إلى جانبها.'
});
export const message = e => MESSAGES[e?.code] || 'حدث خطأ غير متوقع؛ لم يتغير شيء.';
