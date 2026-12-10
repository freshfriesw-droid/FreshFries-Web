// UI for account/mfa.html. Shares the LUXE session (same storage key, same origin).
// Secrets shown for enrollment are kept in the DOM only while needed and never stored.
import { loadState, startEnrollment, confirmEnrollment, cancelEnrollment, message } from './ff360-mfa.mjs';

const cfg = document.getElementById('ff360-mfa-config').dataset;
const $ = id => document.getElementById(id);
const show = (id, on) => { $(id).hidden = !on; };
let pending = null;

if (!window.supabase?.createClient) {
  $('status').textContent = 'تعذر تحميل مكتبة الدخول؛ تحقق من الاتصال وأعد التحميل.';
} else {
  const client = window.supabase.createClient(cfg.url, cfg.key, {
    auth: { storageKey: cfg.storage, persistSession: true, autoRefreshToken: true, detectSessionInUrl: false }
  });
  const auth = client.auth;
  const busy = on => { for (const b of document.querySelectorAll('button')) b.disabled = on; };
  const clearSecret = () => { $('qr').removeAttribute('src'); $('secret').textContent = ''; $('code').value = ''; pending = null; };
  async function render() {
    try {
      const s = await loadState(auth);
      clearSecret();
      show('verify', false);
      if (!s.signedIn) { $('status').textContent = message({ code: 'AUTH_REQUIRED' }); show('start', false); show('enrolled', false); return; }
      const verified = s.factors.some(f => f.status === 'verified');
      show('enrolled', verified); show('start', !verified);
      $('level').textContent = s.currentLevel === 'aal2' ? 'محققة بعاملين' : 'كلمة المرور فقط';
      $('status').textContent = verified ? '' : 'لم يُسجَّل تطبيق مصادقة بعد.';
    } catch (e) { $('status').textContent = message(e); }
  }
  $('begin').onclick = async () => {
    busy(true);
    try {
      pending = await startEnrollment(auth, { deviceName: $('device').value });
      $('qr').src = pending.qr; $('secret').textContent = pending.secret;
      show('start', false); show('verify', true); $('status').textContent = 'امسح الرمز ثم أدخل الرمز الظاهر في التطبيق.';
      $('code').focus();
    } catch (e) { $('status').textContent = message(e); } finally { busy(false); }
  };
  $('confirm').onclick = async () => {
    if (!pending) return render();
    busy(true);
    try { await confirmEnrollment(auth, pending.factorId, $('code').value); await render(); $('status').textContent = '✅ تم تسجيل التحقق الثنائي.'; }
    catch (e) { $('status').textContent = message(e); } finally { busy(false); }
  };
  $('cancel').onclick = async () => {
    busy(true);
    try { if (pending) await cancelEnrollment(auth, pending.factorId); } catch (e) { $('status').textContent = message(e); }
    finally { busy(false); await render(); }
  };
  render();
}
