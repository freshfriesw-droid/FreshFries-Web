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

export async function loadState(auth) {
  const { data: s, error: se } = await auth.getSession();
  if (se) throw fail('SESSION_ERROR');
  if (!s?.session?.user) return { signedIn: false, factors: [], currentLevel: null, nextLevel: null };
  const { data: f, error: fe } = await auth.mfa.listFactors();
  if (fe) throw fail('FACTORS_UNAVAILABLE');
  const { data: l, error: le } = await auth.mfa.getAuthenticatorAssuranceLevel();
  if (le) throw fail('LEVEL_UNAVAILABLE');
  const factors = (f?.all || []).filter(x => x.factor_type === 'totp')
    .map(x => ({ id: x.id, name: x.friendly_name || '', status: x.status === 'verified' ? 'verified' : 'unverified', created_at: x.created_at }));
  return { signedIn: true, userId: s.session.user.id, factors, currentLevel: l?.currentLevel ?? null, nextLevel: l?.nextLevel ?? null };
}

// Unverified factors are abandoned attempts: remove them first so a new attempt is clean.
export async function startEnrollment(auth, { deviceName } = {}) {
  const state = await loadState(auth);
  if (!state.signedIn) throw fail('AUTH_REQUIRED');
  if (state.factors.some(f => f.status === 'verified')) throw fail('ALREADY_ENROLLED');
  for (const f of state.factors) {
    const { error } = await auth.mfa.unenroll({ factorId: f.id });
    if (error) throw fail('CLEANUP_FAILED');
  }
  const name = String(deviceName ?? '').trim().slice(0, 40) || 'هاتف';
  const { data, error } = await auth.mfa.enroll({ factorType: 'totp', friendlyName: name + ' ' + new Date().toISOString().slice(0, 10), issuer: ISSUER });
  if (error || !data?.id || !data?.totp?.qr_code || !data?.totp?.secret) throw fail('ENROLL_FAILED');
  if (!/^data:image\/svg\+xml[;,]/.test(data.totp.qr_code)) throw fail('ENROLL_FAILED');
  return { factorId: data.id, qr: data.totp.qr_code, secret: data.totp.secret };
}

export async function confirmEnrollment(auth, factorId, code) {
  if (typeof factorId !== 'string' || !factorId) throw fail('INVALID_FACTOR');
  const digits = normalizeCode(code);
  const { error } = await auth.mfa.challengeAndVerify({ factorId, code: digits });
  if (error) throw fail(/invalid|expired|mismatch/i.test(error.message || '') ? 'WRONG_CODE' : 'VERIFY_FAILED');
  const after = await loadState(auth);
  if (!after.factors.some(f => f.id === factorId && f.status === 'verified') || after.currentLevel !== 'aal2') throw fail('VERIFY_NOT_CONFIRMED');
  return after;
}

// Only an unfinished (unverified) registration can be removed here. Removing a verified
// factor is part of the owner-approved emergency/recovery procedure, not this page.
export async function cancelEnrollment(auth, factorId) {
  const state = await loadState(auth);
  const f = state.factors.find(x => x.id === factorId);
  if (!f) throw fail('INVALID_FACTOR');
  if (f.status === 'verified') throw fail('VERIFIED_FACTOR_LOCKED');
  const { error } = await auth.mfa.unenroll({ factorId });
  if (error) throw fail('CLEANUP_FAILED');
  return loadState(auth);
}

export const MESSAGES = Object.freeze({
  AUTH_REQUIRED: 'سجّل الدخول إلى LUXE أولًا من هذا المتصفح، ثم افتح هذه الصفحة.',
  ALREADY_ENROLLED: 'التحقق الثنائي مسجّل لهذا الحساب.',
  INVALID_CODE: 'أدخل الرمز المكوّن من 6 أرقام كما يظهر في التطبيق.',
  WRONG_CODE: 'الرمز غير صحيح أو انتهت صلاحيته؛ أدخل الرمز الحالي.',
  VERIFY_FAILED: 'تعذر التحقق الآن؛ حاول مرة أخرى.',
  VERIFY_NOT_CONFIRMED: 'لم يؤكد الخادم التسجيل؛ أعد المحاولة.',
  ENROLL_FAILED: 'تعذر بدء التسجيل؛ حاول لاحقًا.',
  CLEANUP_FAILED: 'تعذر إزالة محاولة تسجيل سابقة غير مكتملة.',
  VERIFIED_FACTOR_LOCKED: 'لا يمكن حذف عامل مسجّل من هنا؛ يتم ذلك بإجراء الطوارئ المعتمد.',
  INVALID_FACTOR: 'محاولة التسجيل غير موجودة؛ ابدأ من جديد.',
  SESSION_ERROR: 'تعذر قراءة الجلسة؛ أعد تحميل الصفحة.',
  FACTORS_UNAVAILABLE: 'تعذر قراءة حالة التحقق الثنائي.',
  LEVEL_UNAVAILABLE: 'تعذر قراءة مستوى التحقق.'
});
export const message = e => MESSAGES[e?.code] || 'حدث خطأ غير متوقع؛ لم يتغير شيء.';
