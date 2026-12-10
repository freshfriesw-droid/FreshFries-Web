// UI for account/mfa.html. Shares the LUXE session (same storage key, same origin).
// Secrets shown for enrollment are kept in the DOM only while needed and never stored.
//
// Lifecycle binding: the page works for exactly one identity (user id + session id) at a
// time. Any sign-out, sign-in or account switch, in this tab or another tab of the same
// browser, clears the QR, manual key and typed code synchronously and bumps a generation
// counter; every asynchronous result checks the generation and is dropped if it is stale.
import { loadState, startEnrollment, confirmEnrollment, cancelEnrollment, message, sessionIdentity, sameIdentity } from './ff360-mfa.mjs';

const cfg = document.getElementById('ff360-mfa-config').dataset;
const $ = id => document.getElementById(id);
const show = (id, on) => { $(id).hidden = !on; };
let pending = null;   // { factorId, qr, secret, identity }
let bound = null;     // identity the page currently shows
let gen = 0;          // bumped on every identity change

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
  const busy = on => { for (const b of document.querySelectorAll('button')) b.disabled = on; };

  // Synchronous: called from event handlers before any await.
  function identityChanged(next) {
    if (sameIdentity(bound, next)) return false;
    gen += 1;
    clearSecret();
    show('start', false); show('enrolled', false);
    bound = next;
    $('status').textContent = next ? 'جارٍ التحقق من الجلسة…' : message({ code: 'AUTH_REQUIRED' });
    setTimeout(render, 0);   // never call auth from inside an auth callback
    return true;
  }
  function storedIdentity() {
    try { return sessionIdentity(JSON.parse(localStorage.getItem(cfg.storage) || 'null')); } catch { return null; }
  }
  auth.onAuthStateChange((_event, session) => { identityChanged(sessionIdentity(session)); });
  window.addEventListener('storage', e => { if (e.key === cfg.storage || e.key === null) identityChanged(storedIdentity()); });
  window.addEventListener('pageshow', () => identityChanged(storedIdentity()));
  document.addEventListener('visibilitychange', () => { if (!document.hidden) identityChanged(storedIdentity()); });

  // Runs an async step for the current generation; returns undefined if it became stale.
  async function step(fn) {
    const mine = gen;
    busy(true);
    try {
      const out = await fn();
      return mine === gen ? { ok: true, out } : undefined;
    } catch (e) {
      if (mine !== gen) return undefined;
      if (e?.code === 'USER_CHANGED' || e?.code === 'AUTH_REQUIRED') { identityChanged(storedIdentity()); if (mine === gen) { clearSecret(); } }
      return { ok: false, e };
    } finally { busy(false); }
  }

  async function render() {
    const r = await step(() => loadState(auth));
    if (!r) return;
    if (!r.ok) { $('status').textContent = message(r.e); return; }
    const s = r.out;
    if (!sameIdentity(bound, s.identity)) { if (identityChanged(s.identity)) return; }
    if (!s.signedIn) { clearSecret(); $('status').textContent = message({ code: 'AUTH_REQUIRED' }); show('start', false); show('enrolled', false); return; }
    const verified = s.factors.some(f => f.status === 'verified');
    if (verified) clearSecret();
    show('enrolled', verified); show('start', !verified && !pending);
    $('level').textContent = s.currentLevel === 'aal2' ? 'محققة بعاملين' : 'كلمة المرور فقط';
    if (!pending) $('status').textContent = verified ? '' : 'لم يُسجَّل تطبيق مصادقة بعد.';
  }

  async function begin(replaceUnverified) {
    clearSecret();
    const r = await step(() => startEnrollment(auth, { deviceName: $('device').value, expect: bound, replaceUnverified }));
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
      if (r.e?.code === 'INVALID_FACTOR') { clearSecret(); await render(); }
      $('status').textContent = message(r.e);
      return;
    }
    clearSecret();
    await render();
    $('status').textContent = '✅ تم تسجيل التحقق الثنائي.';
  };
  $('cancel').onclick = async () => {
    const p = pending;
    clearSecret();
    if (p) {
      const r = await step(() => cancelEnrollment(auth, p.factorId, p.identity));
      if (r && !r.ok) $('status').textContent = message(r.e);
    }
    render();
  };
  bound = storedIdentity();
  render();
}
