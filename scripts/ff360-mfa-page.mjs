// UI for account/mfa.html. Shares the LUXE session (same storage key, same origin).
// Secrets shown for enrollment are kept in the DOM only while needed and never stored.
//
// Lifecycle binding: the page works for exactly one identity (user id + session id) at a
// time. Any sign-out, sign-in or account switch, in this tab or another tab of the same
// browser, clears the QR, manual key and typed code synchronously and bumps a generation
// counter; every asynchronous result checks the generation and is dropped if it is stale.
import { loadState, startEnrollment, confirmEnrollment, message, identityOrNull, sameIdentity } from './ff360-mfa.mjs';

const cfg = document.getElementById('ff360-mfa-config').dataset;
const $ = id => document.getElementById(id);
const show = (id, on) => { $(id).hidden = !on; };
let pending = null;   // { factorId, qr, secret, identity }
let bound = null;     // identity the page currently shows
let gen = 0;          // bumped on every identity change
// Lifecycle comparison only: "signed out" and "signed out" are the same page state, so no
// re-render is scheduled for it. Authorization still uses sameIdentity (null never matches).
const sameLifecycle = (a, b) => (a === null && b === null) || sameIdentity(a, b);

function clearSecret() {
  $('qr').removeAttribute('src'); $('secret').textContent = ''; $('code').value = '';
  pending = null; show('verify', false); show('resume', false);
}

if (!window.supabase?.createClient) {
  $('status').textContent = 'تعذر تحميل مكتبة الدخول؛ تحقق من الاتصال وأعد التحميل.';
} else {
  const client = window.supabase.createClient(cfg.url, cfg.key, {
    auth: { storageKey: cfg.storage, persistSession: true, autoRefreshToken: true, detectSessionInUrl: false }
  });
  const auth = client.auth;
  // Busy state is counted per generation: a stale step that finishes while newer work runs
  // cannot enable the controls, and a stale step that hangs does not block the new identity.
  const inflight = new Map();
  const refreshBusy = () => { const on = (inflight.get(gen) || 0) > 0; for (const b of document.querySelectorAll('button')) b.disabled = on; };
  // Errors that end the attempt shown on the page, whatever the listeners report later:
  // the QR, manual key and code are cleared at once and every in-flight result is dropped.
  const ENDS_ATTEMPT = new Set(['USER_CHANGED', 'AUTH_REQUIRED', 'INVALID_SESSION', 'SESSION_CHANGED_AFTER_VERIFY']);
  function endAttempt() {
    gen += 1;
    clearSecret();
    show('start', false); show('enrolled', false);
    refreshBusy();
  }

  // Synchronous: called from event handlers before any await.
  function identityChanged(next) {
    if (sameLifecycle(bound, next)) return false;
    gen += 1;
    clearSecret();
    show('start', false); show('enrolled', false);
    refreshBusy();
    bound = next;
    $('status').textContent = next ? 'جارٍ التحقق من الجلسة…' : message({ code: 'AUTH_REQUIRED' });
    setTimeout(render, 0);   // never call auth from inside an auth callback
    return true;
  }
  function storedIdentity() {
    try { return identityOrNull(JSON.parse(localStorage.getItem(cfg.storage) || 'null')); } catch { return null; }
  }
  auth.onAuthStateChange((_event, session) => { identityChanged(identityOrNull(session)); });
  window.addEventListener('storage', e => { if (e.key === cfg.storage || e.key === null) identityChanged(storedIdentity()); });
  window.addEventListener('pageshow', () => identityChanged(storedIdentity()));
  document.addEventListener('visibilitychange', () => { if (!document.hidden) identityChanged(storedIdentity()); });

  // Runs an async step for the current generation; returns undefined if it became stale.
  async function step(fn) {
    const mine = gen;
    inflight.set(mine, (inflight.get(mine) || 0) + 1);
    refreshBusy();
    try {
      const out = await fn();
      return mine === gen ? { ok: true, out } : undefined;
    } catch (e) {
      if (mine !== gen) return undefined;
      if (ENDS_ATTEMPT.has(e?.code)) {
        endAttempt();                      // synchronous, before any listener delivery
        identityChanged(storedIdentity());
      }
      return { ok: false, e };
    } finally {
      const left = (inflight.get(mine) || 1) - 1;
      if (left) inflight.set(mine, left); else inflight.delete(mine);
      refreshBusy();
    }
  }

  async function render() {
    const r = await step(() => loadState(auth));
    if (!r) return;
    if (!r.ok) { $('status').textContent = message(r.e); return; }
    const s = r.out;
    if (!sameLifecycle(bound, s.identity)) { if (identityChanged(s.identity)) return; }
    if (!s.signedIn) { clearSecret(); $('status').textContent = message({ code: 'AUTH_REQUIRED' }); show('start', false); show('enrolled', false); return; }
    const verified = s.factors.some(f => f.status === 'verified');
    if (verified) clearSecret();
    show('enrolled', verified); show('start', !verified && !pending);
    $('level').textContent = s.currentLevel === 'aal2' ? 'محققة بعاملين' : 'كلمة المرور فقط';
    if (!pending) $('status').textContent = verified ? '' : 'لم يُسجَّل تطبيق مصادقة بعد.';
  }

  async function begin(alongsideUnverified) {
    clearSecret();
    const r = await step(() => startEnrollment(auth, { deviceName: $('device').value, expect: bound, alongsideUnverified }));
    if (!r) return;
    if (!r.ok) {
      $('status').textContent = message(r.e);
      if (r.e?.code === 'PENDING_EXISTS') { show('start', false); show('resume', true); }
      return;
    }
    pending = r.out;
    $('qr').src = pending.qr; $('secret').textContent = pending.secret;
    show('start', false); show('resume', false); show('verify', true);
    $('status').textContent = 'امسح الرمز ثم أدخل الرمز الظاهر في التطبيق.';
    $('code').focus();
  }
  $('begin').onclick = () => begin(false);
  $('restart').onclick = () => begin(true);
  $('keep').onclick = () => { show('resume', false); render(); };
  $('confirm').onclick = async () => {
    if (!pending) return render();
    const p = pending;
    const r = await step(() => confirmEnrollment(auth, p.factorId, $('code').value, p.identity));
    if (!r) return;
    if (!r.ok) {
      if (r.e?.code === 'INVALID_FACTOR' || r.e?.code === 'ALREADY_ENROLLED') {
        const mine = gen;
        clearSecret(); await render();
        if (mine !== gen) return;
      }
      $('status').textContent = message(r.e);
      return;
    }
    // Success is written only for the generation and identity that confirmed: render() awaits
    // the server, and a sign-out or switch during it must not end with a success message.
    const mine = gen;
    clearSecret();
    await render();
    if (mine !== gen || !sameIdentity(bound, p.identity)) return;
    $('status').textContent = '✅ تم تسجيل التحقق الثنائي.';
  };
  // Closing only forgets the QR and key in this page; nothing is deleted on the server.
  $('cancel').onclick = async () => {
    const mine = gen;
    clearSecret();
    await render();
    if (mine === gen) $('status').textContent = 'أُغلقت المحاولة في هذه الصفحة دون حذف شيء.';
  };
  bound = storedIdentity();
  render();
}
