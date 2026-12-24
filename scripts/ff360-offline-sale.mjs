// FF360 F7 / D3 — the cashier's sale while the network is down.
//
// Off unless window.FF_CONFIG.offline_sale === true. The operating rules in
// docs/f7/offline-conflict-rules.md still need the owner's approval, so the published page
// does not load this file.
//
// One sale is ONE command in the durable queue (ff360-offline-queue.mjs): the draft, the
// invoice and the full collection, each with its own request id fixed when the sale is
// saved. Sending repeats the three steps with those same ids; the server returns what it
// already has, so a lost reply or a restart never makes a second invoice or collection.
import { createOfflineQueue, indexedDbStore, webLock, localLock } from './ff360-offline-queue.mjs';

export const PREPARED_MS = 12 * 3600 * 1000;
const REFRESH_MS = 10 * 60 * 1000;
export const METHODS = Object.freeze({ cash: 'نقدي', wallet: 'محفظة', bank: 'بنك' });
export const STATE_NAMES = Object.freeze({
  pending: 'بانتظار الإرسال', sending: 'قيد الإرسال', done: 'مؤكد', conflict: 'يحتاج مراجعة المدير',
  rejected: 'مرفوض — يحتاج مراجعة المدير', blocked: 'موقوف', void_local: 'ملغى محليًا',
});
const MAX_LINES = 50;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const fail = (code, detail) => Object.assign(new Error(detail ? code + ': ' + detail : code), { code });
const uuid4 = () => {
  if (typeof crypto.randomUUID === 'function') return crypto.randomUUID();
  const b = crypto.getRandomValues(new Uint8Array(16));
  b[6] = (b[6] & 15) | 64; b[8] = (b[8] & 63) | 128;
  const h = Array.from(b, x => x.toString(16).padStart(2, '0')).join('');
  return [h.slice(0, 8), h.slice(8, 12), h.slice(12, 16), h.slice(16, 20), h.slice(20)].join('-');
};

/**
 * Items that can be sold offline: available now, sold on their own, and matched to exactly one
 * operational row at the same price. An item that cannot be proven is left out, never guessed.
 */
export function offlineItems(catalog, rows) {
  if (catalog?.version !== 'V14' || !catalog.options || !Array.isArray(catalog.onionOptions) || !Array.isArray(rows)) throw fail('CATALOG');
  const out = [];
  for (const [option_id, o] of Object.entries(catalog.options)) {
    if (o?.available !== true || o.requiresMeal !== false || !Number.isSafeInteger(o.price) || o.price < 1) continue;
    const found = rows.filter(r => r?.ff360_sku === o.sku && Array.isArray(r.ff360_options) && r.ff360_options.includes(option_id) && r.active !== false);
    if (found.length !== 1 || Number(found[0].price) !== o.price || typeof found[0].name !== 'string' || !found[0].name) continue;
    out.push(Object.freeze({ option_id, sku: o.sku, name: found[0].name, price: o.price, notes: Object.freeze(/^b[1-4]$/.test(option_id) ? [...catalog.onionOptions] : ['']) }));
  }
  if (!out.length) throw fail('CATALOG', 'nothing to sell');
  return Object.freeze(out);
}

/** The queued command of one sale: rows priced from the prepared list and paid in full by one method. */
export function buildSale(prepared, cart, payment, { uuid = uuid4 } = {}) {
  if (!Array.isArray(cart) || cart.length < 1 || cart.length > MAX_LINES) throw fail('CART');
  let total = 0;
  const seen = new Set();
  const rows = cart.map(c => {
    const item = prepared.items.find(i => i.option_id === c?.option_id);
    const key = JSON.stringify([c?.option_id, c?.note]);
    if (!item || !item.notes.includes(c.note) || seen.has(key) || !Number.isSafeInteger(c.qty) || c.qty < 1 || c.qty > 100) throw fail('CART');
    seen.add(key);
    total += item.price * c.qty;
    return { name: item.name, qty: c.qty, price: item.price, item_notes: c.note, ff360_option_id: item.option_id, ff360_sku: item.sku };
  });
  if (!Number.isSafeInteger(total) || total > 100000000) throw fail('CART');
  if (!payment || !Object.hasOwn(METHODS, payment.method)) throw fail('PAYMENT');
  const ref = payment.method === 'cash' ? null : String(payment.reference ?? '').trim();
  if (ref !== null && (ref.length < 1 || ref.length > 160 || /[\u0000-\u001f\u007f]/.test(ref))) throw fail('PAYMENT');
  const ids = [uuid(), uuid(), uuid()];
  if (ids.some(x => !UUID.test(x)) || new Set(ids).size !== 3) throw fail('INVALID_REQUEST_ID');
  return {
    business_day: prepared.business_day, catalog_hash: prepared.catalog_hash, rows, total: String(total),
    method: payment.method, external_ref: ref, draft_request: ids[0], invoice_request: ids[1], collect_request: ids[2],
  };
}

/**
 * post(body) -> the server's verified result for exactly that body, or throws { status } for an HTTP
 * answer and a TypeError/AbortError when nothing was heard. A definite refusal is checked once by
 * request id first: the step may have been saved by an earlier send whose reply was lost.
 */
export function saleTransport({ post, sameSession }) {
  const coded = e => {
    if (e?.status === 400) return fail('22023');
    if (e?.status === 401 || e?.status === 403) return fail('42501');
    if (e?.status === 409) return fail('55000');
    return Object.assign(fail(e?.code || 'NETWORK'), { status: e?.status });
  };
  return {
    async send({ kind, scope, payload: p }) {
      if (kind !== 'sale') throw fail('INVALID_KIND');
      const at = { branch_id: scope.branch_id, desk_code: scope.desk_id };
      const guard = async () => { if (!(await sameSession(scope))) throw fail('SCOPE_MISMATCH'); };
      const step = async (body, find) => {
        await guard();
        try { return idOf(await post(body)); } catch (e) {
          if (e?.status !== 400 && e?.status !== 409) throw coded(e);
          await guard();
          let known;
          try { known = await find(); } catch (again) { throw again?.status === 400 || again?.status === 409 ? coded(e) : coded(again); }
          if (known) return known;
          throw coded(e);
        }
      };
      const idOf = r => { if (typeof r?.id !== 'string' || !UUID.test(r.id)) throw fail('NETWORK', 'unverified'); return r.id; };
      const lookup = (target, reference_id) => async () => {
        const r = await post({ action: 'cashier_sale', ...at, command: 'lookup', payload: { target, reference_id } });
        return r.found ? idOf(r) : null;
      };
      const draft_id = await step(
        { action: 'cashier_pos_draft_save', request_id: p.draft_request, ...at, business_day: p.business_day, catalog_hash: p.catalog_hash, rows: p.rows },
        async () => {
          const r = await post({ action: 'cashier_pos_draft_review', ...at, business_day: p.business_day, request_id: p.draft_request });
          return r.records[0] ? idOf(r.records[0]) : null;
        });
      const invoice_id = await step(
        { action: 'cashier_sale', ...at, command: 'invoice_issue', payload: { request_id: p.invoice_request, draft_id, shift_id: scope.shift_id } },
        lookup('invoice_issue', p.invoice_request));
      await step(
        { action: 'cashier_sale', ...at, command: 'collect', payload: { request_id: p.collect_request, invoice_id, shift_id: scope.shift_id, method: p.method, amount: p.total, external_ref: p.external_ref } },
        lookup('collect', p.collect_request));
      return { server_id: invoice_id };
    },
  };
}

/** Values of the provisional slip. The number is the device's own; the official one comes from the server. */
export function saleSheet(record, branch) {
  const p = record.payload;
  return {
    title: 'إيصال مؤقت ' + record.local_no, heading: 'إيصال مؤقت — ليس فاتورة رسمية',
    before: [['الرقم المؤقت', record.local_no], ['الفرع', branch], ['اليوم التشغيلي', p.business_day], ['وقت البيع', new Date(record.created_at).toLocaleString('en-GB', { timeZone: 'Asia/Aden', hour12: false })]],
    lines: p.rows.map(r => ({ name: r.name, quantity: r.qty, unit_price: String(r.price), line_total: String(r.price * r.qty), notes: r.item_notes || null })),
    after: [['الإجمالي', p.total + ' ر.ي'], ['المدفوع ' + METHODS[p.method], p.total + ' ر.ي'], ...(p.external_ref ? [['مرجع التحويل', p.external_ref]] : [])],
    foot: 'بيع محفوظ على الجهاز. يصدر رقم الفاتورة بعد عودة الاتصال.',
  };
}

const deviceId = storage => {
  let id = storage.getItem('ff360-offline-device');
  if (!/^POS-[0-9A-F]{8}$/.test(id || '')) {
    id = 'POS-' + uuid4().slice(0, 8).toUpperCase();
    storage.setItem('ff360-offline-device', id);
  }
  return id;
};

// What a prepared device keeps so that the sale screen can open again without a network: ids, the branch and the
// price list. No customer, order, token or amount is in it. offline.html reads it; only a cashier's preparation writes it.
const READY_KEY = 'ff360-offline-ready', SHELL = 'ff360-offline-sale-v1';
const SHELL_FILES = ['./ff360-offline-start.mjs', './ff360-offline-sale.mjs', './ff360-offline-queue.mjs', './ff360-thermal-print.mjs'];
const listed = i => typeof i?.option_id === 'string' && typeof i.sku === 'string' && typeof i.name === 'string' && !!i.name && Number.isSafeInteger(i.price) && i.price > 0 && Array.isArray(i.notes) && i.notes.length > 0 && i.notes.every(n => typeof n === 'string');
export function readReady(storage) {
  let r;
  try { r = JSON.parse(storage.getItem(READY_KEY)); } catch { return null; }
  const p = r?.prepared;
  if (r?.v !== 1 || ![r.employee, r.session, r.branch_id, r.shift_id].every(x => UUID.test(x)) || !/^[a-z][a-z0-9_]{0,63}$/.test(r.desk || '') || typeof r.branch !== 'string' || !r.branch) return null;
  if (!Number.isSafeInteger(p?.at) || !/^\d{4}-\d{2}-\d{2}$/.test(p.business_day || '') || !/^[0-9a-f]{64}$/.test(p.catalog_hash || '') || !Array.isArray(p.items) || !p.items.length || !p.items.every(listed)) return null;
  return r;
}
export function forgetReady(storage = globalThis.localStorage) { try { storage.removeItem(READY_KEY); } catch { /* nothing kept */ } }

/**
 * The panel under the cashier's sale screen.
 * deps: context() -> { employee, session, branch_id, branch, desk } | null, post(body), read() -> { catalog, rows },
 *       slipButtons(label, make, say), confirm(text), online().
 */
export function mountOfflineSale(host, deps, { store, storage = globalThis.localStorage, now = () => Date.now(), uuid = uuid4, restored = null, files = globalThis.caches } = {}) {
  const el = (tag, text, cls) => { const n = document.createElement(tag); if (text !== undefined) n.textContent = text; if (cls) n.className = cls; return n; };
  const button = (text, fn, cls = 'outline') => { const b = el('button', text, cls); b.type = 'button'; b.onclick = fn; return b; };
  const panel = el('section', undefined, 'card'); panel.id = 'ff360OfflineSale'; panel.dir = 'rtl'; panel.hidden = true; panel.dataset.ffMenuFold = '1'; // never folded: the unsent count must stay in sight
  const status = el('p', '', 'muted'), counts = el('p', '', 'muted'), items = el('div', undefined, 'actions'), cartBox = el('div'), pay = el('div', undefined, 'actions'), list = el('div');
  status.setAttribute('role', 'status'); counts.id = 'ff360OfflineCounts'; status.id = 'ff360OfflineStatus'; items.id = 'ff360OfflineItems'; cartBox.id = 'ff360OfflineCart'; list.id = 'ff360OfflineList';
  const method = el('select'), ref = el('input'), refLabel = el('label', 'مرجع التحويل ');
  for (const [k, v] of Object.entries(METHODS)) method.append(new Option(v, k));
  method.id = 'ff360OfflineMethod'; method.setAttribute('aria-label', 'طريقة الدفع'); ref.id = 'ff360OfflineRef'; ref.type = 'text'; ref.maxLength = 160; ref.autocomplete = 'off'; refLabel.append(ref);
  const showRef = on => { refLabel.style.display = on ? '' : 'none'; }; // the page's label style beats [hidden]
  showRef(false);
  const save = button('حفظ البيع على الجهاز', () => void sell(), 'primary'), sync = button('إرسال المبيعات المحفوظة', () => void send()), prepare = button('تجهيز العمل دون إنترنت', () => void ready());
  save.id = 'ff360OfflineSave'; sync.id = 'ff360OfflineSync'; prepare.id = 'ff360OfflinePrepare';
  pay.append(method, refLabel, save);
  const top = el('div', undefined, 'actions'); top.append(prepare, sync);
  panel.append(el('h3', 'البيع عند انقطاع الإنترنت'), el('p', 'جهّزه والاتصال متاح وورديتك مفتوحة. البيع المحفوظ يُرسل مرة واحدة عند عودة الاتصال. إن أُغلق التطبيق أثناء الانقطاع فافتحه من جديد على الجهاز نفسه، ولا تسجّل الخروج ولا تمسح بياناته.', 'muted'), top, status, counts, items, cartBox, pay, list);
  host.append(panel);

  let prepared = null, cart = [], busy = false, actor = '', shift = null;
  // Kept only after a complete preparation. A failure here leaves the open screen working and only loses the restart.
  async function remember(c) {
    try {
      if (files) await (await files.open(SHELL)).addAll(SHELL_FILES.map(f => new Request(new URL(f, import.meta.url), { cache: 'reload' })));
      if (keyOf(context()) !== prepared?.key || !shift) return;
      storage.setItem(READY_KEY, JSON.stringify({ v: 1, employee: c.employee, session: c.session, branch_id: c.branch_id, branch: c.branch, desk: c.desk, shift_id: shift.id, prepared: { at: prepared.at, items: prepared.items, business_day: prepared.business_day, catalog_hash: prepared.catalog_hash } }));
    } catch { /* the page must simply stay open, as before */ }
  }
  const say = t => { status.textContent = t; };
  const context = () => { const c = deps.context(); return c && c.employee && c.session ? c : null; };
  const keyOf = c => (c ? JSON.stringify([c.employee, c.branch_id, c.desk]) : '');
  const usable = () => { const c = context(); return !!c && !!prepared && prepared.key === keyOf(c) && now() - prepared.at < PREPARED_MS && prepared.at - now() < 300000; };
  const scope = () => { const c = context(); return c && shift && shift.key === keyOf(c) ? { employee_id: c.employee, branch_id: c.branch_id, shift_id: shift.id, desk_id: c.desk, session_id: c.session } : null; };
  const queue = createOfflineQueue({
    store: store || indexedDbStore(), deviceId: deviceId(storage), kinds: ['sale'], now, uuid,
    lock: globalThis.navigator?.locks ? webLock('ff360-offline-sale') : localLock(),
    getScope: async () => scope(),
    transport: saleTransport({ post: deps.post, sameSession: async s => { const c = scope(); return !!c && c.employee_id === s.employee_id && c.branch_id === s.branch_id && c.shift_id === s.shift_id && c.desk_id === s.desk_id; } }),
  });

  function paint() {
    const c = context(), key = keyOf(c);
    if (key !== actor) { actor = key; cart = []; prepared = null; shift = null; say(''); list.replaceChildren(); counts.textContent = '';
      if (restored && c && c.employee === restored.employee) { prepared = Object.freeze({ key, ...restored.prepared }); shift = { key, id: restored.shift_id }; } }
    panel.hidden = !c;
    const can = usable();
    prepare.disabled = busy || !c; sync.disabled = busy || !scope();
    save.disabled = busy || !can || !cart.length; method.disabled = ref.disabled = busy || !can;
    items.replaceChildren(...(can ? prepared.items.flatMap(i => i.notes.map(note => {
      const b = button(i.name + (note ? ' — ' + note : '') + ' · ' + i.price, () => change(i.option_id, note, 1)); b.dataset.ff360OfflineItem = i.option_id; b.disabled = busy; return b;
    })) : []));
    let total = 0;
    cartBox.replaceChildren(...cart.map(x => {
      const i = prepared.items.find(y => y.option_id === x.option_id), row = el('div', undefined, 'actions');
      total += i.price * x.qty;
      const minus = button('−', () => change(x.option_id, x.note, -1)), plus = button('+', () => change(x.option_id, x.note, 1));
      minus.setAttribute('aria-label', 'تقليل كمية ' + i.name); plus.setAttribute('aria-label', 'زيادة كمية ' + i.name); minus.disabled = busy; plus.disabled = busy || x.qty >= 100;
      row.append(el('span', x.qty + ' × ' + i.name + (x.note ? ' — ' + x.note : '') + ' = ' + i.price * x.qty + ' ر.ي'), minus, plus); return row;
    }), ...(cart.length ? [el('strong', 'الإجمالي: ' + total + ' ر.ي')] : []));
  }
  function change(option_id, note, by) {
    if (busy || !usable()) return;
    const at = cart.findIndex(x => x.option_id === option_id && x.note === note);
    if (at < 0) { if (by > 0 && cart.length < MAX_LINES) cart.push({ option_id, note, qty: 1 }); }
    else { const qty = cart[at].qty + by; if (qty < 1) cart.splice(at, 1); else if (qty <= 100) cart[at] = { ...cart[at], qty }; }
    paint();
  }
  async function draw() {
    if (!scope()) { paint(); return; }
    const key = actor, [sum, rows] = [await queue.summary(), await queue.list()];
    if (key !== keyOf(context())) return;
    const waiting = sum.pending + sum.sending;
    counts.textContent = 'بانتظار الإرسال: ' + waiting + ' · مؤكد: ' + sum.done + ' · يحتاج مراجعة المدير: ' + sum.needs_review + (sum.other_scope_unsent ? ' · على هذا الجهاز لوردية أو كاشير آخر: ' + sum.other_scope_unsent : '') + (waiting ? ' — لا تُقفل الوردية قبل إرسالها.' : '');
    counts.dataset.waiting = String(waiting);
    const branch = context()?.branch || '';
    list.replaceChildren(...rows.filter(r => r.state !== 'done').concat(rows.filter(r => r.state === 'done').slice(-5)).map(r => {
      const card = el('div', undefined, 'item'), acts = el('div', undefined, 'actions'), said = el('p', '', 'muted');
      card.dataset.ff360OfflineRecord = r.state; said.setAttribute('role', 'status');
      card.append(el('p', '\u2068' + r.local_no + '\u2069 · ' + r.payload.total + ' ر.ي · ' + METHODS[r.payload.method] + ' · ' + (STATE_NAMES[r.state] || r.state) + (r.server_id ? ' · DEV-' + r.server_id : '')));
      acts.append(...deps.slipButtons('الإيصال المؤقت', () => (card.isConnected && scope() ? saleSheet(r, branch) : null), t => { said.textContent = t; }));
      if (r.state === 'pending' && r.attempts === 0) {
        const why = el('input'); why.type = 'text'; why.maxLength = 300; why.placeholder = 'سبب الإلغاء'; why.setAttribute('aria-label', 'سبب إلغاء ' + r.local_no);
        acts.append(why, button('إلغاء قبل الإرسال', () => void cancel(r, why.value)));
      }
      card.append(acts, said); return card;
    }));
    paint();
  }
  const run = async work => { if (busy) return; busy = true; paint(); try { await work(); } finally { busy = false; try { await draw(); } catch { say('تعذرت قراءة المبيعات المحفوظة على الجهاز؛ لا تغلق التطبيق وأبلغ المدير.'); paint(); } } };
  const ready = () => run(async () => {
    const c = context(), key = keyOf(c); if (!c) return;
    say('جاري التجهيز…');
    try {
      const w = await deps.post({ action: 'cashier_sale', branch_id: c.branch_id, desk_code: c.desk, command: 'workspace', payload: {} });
      if (key !== keyOf(context())) return;
      if (!w.gate_enabled || !w.workspace.shift) { prepared = null; forgetReady(storage); say(!w.gate_enabled ? 'البيع التطويري مغلق حاليًا؛ لا يمكن التجهيز.' : 'لا توجد وردية مفتوحة لك على هذه الخزينة. يفتحها المدير.'); return; }
      const { catalog, rows } = await deps.read(), list = offlineItems(catalog, rows), first = list[0];
      // A preview of one unit returns the server's catalog fingerprint; it saves nothing.
      const p = await deps.post({ action: 'cashier_pos_preview', branch_id: c.branch_id, desk_code: c.desk, business_day: w.business_date, rows: [{ name: first.name, qty: 1, price: first.price, item_notes: first.notes[0], ff360_option_id: first.option_id, ff360_sku: first.sku }], proposed: { cash: '0', wallet: '0', bank: '0' } });
      if (key !== keyOf(context())) return;
      if (!/^[0-9a-f]{64}$/.test(p.catalog_hash || '')) throw fail('CATALOG');
      if (prepared && prepared.catalog_hash !== p.catalog_hash) cart = [];
      prepared = Object.freeze({ key, at: now(), items: list, business_day: w.business_date, catalog_hash: p.catalog_hash }); shift = { key, id: w.workspace.shift.id };
      void globalThis.navigator?.storage?.persist?.();
      void remember(c);
      say('جاهز للعمل دون إنترنت: ' + list.length + ' صنفًا، اليوم التشغيلي ' + w.business_date + '. الوجبات بإضافات تُباع عند توفر الاتصال.');
    } catch { if (key === keyOf(context())) say(usable() ? 'لا اتصال الآن؛ التجهيز السابق ما زال صالحًا.' : 'تعذر التجهيز. يلزم اتصال بالإنترنت مرة واحدة في بداية الوردية.'); }
  });
  const sell = () => run(async () => {
    if (!usable() || !scope() || !cart.length) return;
    let payload;
    try { payload = buildSale(prepared, cart, { method: method.value, reference: ref.value }, { uuid }); } catch (e) { say(e.code === 'PAYMENT' ? 'أدخل مرجع التحويل كما ظهر في المحفظة أو البنك.' : 'راجع الأصناف والكميات.'); return; }
    if (!deps.confirm('استلمت ' + payload.total + ' ر.ي ' + METHODS[payload.method] + '؟ يُحفظ البيع على الجهاز ثم يُرسل.')) { say('لم يُحفظ شيء.'); return; }
    let r;
    try { r = await queue.enqueue({ kind: 'sale', payload }); } catch { say('تعذر حفظ البيع على الجهاز؛ لم يُسجل شيء. لا تسلّم الطلب قبل نجاح الحفظ.'); return; }
    cart = []; ref.value = ''; method.value = 'cash'; showRef(false);
    say('حُفظ البيع بالرقم المؤقت ' + r.local_no + '.');
    if (deps.online()) await push();
  });
  async function push() {
    const r = await queue.flush();
    say({ idle: r.sent ? 'أُرسلت ' + r.sent + ' وتأكدت من الخادم.' : 'لا مبيعات بانتظار الإرسال.', offline: 'لا اتصال بالخادم الآن. المبيعات محفوظة وستُرسل بالمعرّف نفسه.', backoff: 'ستُعاد المحاولة بعد قليل. المبيعات محفوظة.', auth_required: 'سجّل الدخول من جديد لإرسال المبيعات المحفوظة.', scope_changed: 'تغيّر الحساب أو الوردية؛ المبيعات محفوظة لصاحبها.', waiting: 'المبيعات محفوظة وبانتظار ما قبلها.' }[r.status] || 'المبيعات محفوظة.');
  }
  const send = () => run(push);
  const cancel = (r, reason) => run(async () => {
    try { await queue.voidLocal(r.id, reason); say('أُلغي ' + r.local_no + ' قبل إرساله. أعد المبلغ للعميل.'); }
    catch (e) { say(e.code === 'INVALID_REASON' ? 'اكتب سبب الإلغاء (5 أحرف على الأقل).' : 'لا يمكن إلغاؤه هنا؛ قد يكون وصل إلى الخادم. راجع المدير.'); }
  });
  method.onchange = () => { showRef(method.value !== 'cash'); ref.value = ''; };
  // Prepared by itself when the cashier signs in, then kept fresh while the network is up and no sale is open.
  const tick = () => {
    if (busy || !context() || !deps.online()) return;
    if (!usable() || !scope() || (!cart.length && now() - prepared.at > REFRESH_MS)) void ready().then(() => (counts.dataset.waiting > 0 ? send() : undefined));
    else if (counts.dataset.waiting > 0) void send();
  };
  globalThis.addEventListener?.('online', tick);
  const timer = setInterval(tick, 60000);
  const refresh = () => { const was = actor; paint(); if (actor && actor !== was) tick(); };
  refresh();
  if (restored) {
    top.style.display = 'none';
    say(usable() ? 'يعمل دون إنترنت. البيع يُحفظ على الجهاز باسم الكاشير الذي جهّزه، ويُرسل بعد فتح النظام والاتصال متاح.' : 'انتهت صلاحية التجهيز (12 ساعة) أو ساعة الجهاز غير صحيحة. لا بيع جديد قبل عودة الاتصال؛ المبيعات المحفوظة باقية.');
    void draw().catch(() => say('تعذرت قراءة المبيعات المحفوظة على الجهاز؛ لا تمسح بيانات التطبيق وراجع المدير.'));
  }
  return { sync: refresh, prepare: ready, send, queue, destroy() { clearInterval(timer); globalThis.removeEventListener?.('online', tick); panel.remove(); } };
}
