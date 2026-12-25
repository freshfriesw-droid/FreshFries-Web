// Synthetic stand-in for the cashier actions of ff360-master-editor, for tests only.
// It keeps the server's promises that matter here: one record per request id, the same answer on
// replay, 409 for a changed body under the same id, for a closed shift and for a changed catalog.
const id = n => '00000000-0000-4000-8000-' + String(n).padStart(12, '0');
export const IDS = Object.freeze({ employee: id(1), session: id(2), branch: id(21), shift: id(500), desk: 'qa_desk', day: '2026-12-24' });
export const HASH = 'a'.repeat(64);
export const NOTES = ['بصل مشوي', 'بدون بصل'];

export function catalog(now = Date.now()) {
  const options = {};
  for (let i = 1; i <= 26; i++) options['m' + i] = { sku: 'QA-MN-' + i, name: 'QA ' + i, price: 500 + i * 50, available: i !== 26, requiresMeal: false };
  for (let i = 1; i <= 3; i++) options['b' + i] = { sku: 'FF-BG-00' + i, name: 'QA burger ' + i, price: 1500 + i, available: true, requiresMeal: false };
  options.a1 = { sku: 'QA-ADD-1', name: 'QA addition', price: 300, available: true, requiresMeal: true, linkAddonIds: ['cheese'] };
  const rows = Object.entries(options).map(([k, o]) => ({ id: 'row-' + k, name: o.name, price: String(o.price), active: true, ff360_sku: o.sku, ff360_options: [k] }));
  return { catalog: { version: 'V14', serverNow: new Date(now).toISOString(), options, rules: {}, addonSkus: { cheese: 'QA-ADD-1' }, onionOptions: NOTES }, rows };
}

export function createServer() {
  const S = { offline: true, devices: new Map(), gate: true, shift: true, hash: HASH, mode: () => 'ok', calls: [], drafts: new Map(), invoices: new Map(), collections: new Map(), n: 1000 };
  const no = { financial_posting: false, payment_confirmed: false, can_issue_invoice: false, commercial_activation: false };
  const refuse = status => { throw Object.assign(new Error('refused'), { status }); };
  const once = (map, key, body, make) => {
    const text = JSON.stringify(body), old = map.get(key);
    if (old) { if (old.text !== text) refuse(409); return { ...old, reused: true }; }
    const row = { id: id(++S.n), text, ...make() };
    map.set(key, row);
    return { ...row, reused: false };
  };
  const lines = rows => rows.map(r => ({ option_id: r.ff360_option_id, sku: r.ff360_sku, name: r.name, quantity: r.qty, unit_price: r.price, line_total: r.qty * r.price, notes: r.item_notes, meal_ref: null, addon_id: null }));
  const sum = rows => rows.reduce((n, r) => n + r.qty * r.price, 0);
  function answer(b) {
    if (b.branch_id !== IDS.branch || b.desk_code !== IDS.desk) refuse(403);
    if (b.action === 'offline_shift') {
      const { shift_id, device_id } = b.payload, key = shift_id + '|' + device_id, old = S.devices.get(key)?.state;
      if (shift_id !== IDS.shift) refuse(403);
      if (b.command === 'register') { if (!S.offline || !S.gate || !S.shift) refuse(409); if (old !== 'register') S.devices.set(key, { state: 'register' }); }
      else { if (!old) refuse(400); if (old === 'register') S.devices.set(key, { state: 'release', review: b.payload.review_count }); }
      return { mode: 'offline_shift_device', branch_id: b.branch_id, desk_code: b.desk_code, command: b.command, shift_id, device_id, state: S.devices.get(key).state, commercial_activation: false };
    }
    if (b.action === 'cashier_pos_preview') {
      const t = sum(b.rows);
      return { catalog_hash: S.hash, item_count: b.rows.length, items_subtotal: t, lines: lines(b.rows), ...no, mode: 'pos_preview_only', total: String(t), proposed: b.proposed, allocated: '0', remaining: String(t), draft_persisted: false, branch_id: b.branch_id, business_day: b.business_day, desk_code: b.desk_code };
    }
    if (b.action === 'cashier_pos_draft_save') {
      if (b.catalog_hash !== S.hash) refuse(409); // before the replay check, the strict case for the client
      const r = once(S.drafts, b.request_id, b, () => ({ rows: b.rows, total: sum(b.rows), day: b.business_day, hash: b.catalog_hash }));
      return { id: r.id, state: 'draft', branch_id: b.branch_id, desk_code: b.desk_code, business_date: b.business_day, item_count: b.rows.length, items_subtotal: r.total, catalog_hash: r.hash, lines: lines(b.rows), reused: r.reused, ...no, request_id: b.request_id, mode: 'development_draft_only', draft_persisted: true };
    }
    if (b.action === 'cashier_pos_draft_review') {
      const r = S.drafts.get(b.request_id);
      return { mode: 'development_draft_review_only', branch_id: b.branch_id, desk_code: b.desk_code, business_day: b.business_day, request_id: b.request_id, total: r ? 1 : 0, has_more: false, ...no, records: r ? [{ id: r.id, request_id: b.request_id, branch_id: b.branch_id, desk_code: b.desk_code, business_date: r.day, created_at: '2026-12-24T10:00:00Z', state: 'draft', item_count: r.rows.length, items_subtotal: r.total, catalog_hash: r.hash, lines: lines(r.rows) }] : [] };
    }
    const base = { mode: 'cashier_sale_development_only', branch_id: b.branch_id, desk_code: b.desk_code, command: b.command, gate_enabled: S.gate, commercial_activation: false, ledger_posting: false, inventory_posting: false }, p = b.payload;
    if (b.command === 'workspace') return { ...base, business_date: IDS.day, workspace: { shift: S.gate && S.shift ? { id: IDS.shift, opened_at: '2026-12-24T08:00:00+00:00' } : null, drafts: [], invoices: [] } };
    if (!S.gate) refuse(409);
    if (b.command === 'lookup') {
      const r = (p.target === 'collect' ? S.collections : S.invoices).get(p.reference_id);
      return { ...base, target: p.target, reference_id: p.reference_id, found: !!r, id: r ? r.id : null };
    }
    const map = b.command === 'collect' ? S.collections : S.invoices;
    if (!map.has(p.request_id) && (!S.shift || p.shift_id !== IDS.shift)) refuse(409);
    if (b.command === 'invoice_issue') {
      const draft = [...S.drafts.values()].find(d => d.id === p.draft_id); if (!draft) refuse(400);
      const r = once(S.invoices, p.request_id, b, () => ({ total: draft.total, draft: draft.id }));
      return { ...base, id: r.id, request_id: p.request_id };
    }
    const invoice = [...S.invoices.values()].find(i => i.id === p.invoice_id); if (!invoice) refuse(400);
    const paid = [...S.collections.values()].filter(c => c.invoice === invoice.id && c.request !== p.request_id).reduce((n, c) => n + c.amount, 0);
    if (paid + Number(p.amount) > invoice.total) refuse(409);
    const r = once(S.collections, p.request_id, b, () => ({ invoice: invoice.id, amount: Number(p.amount), method: p.method, ref: p.external_ref, request: p.request_id }));
    return { ...base, id: r.id, request_id: p.request_id };
  }
  /** mode(body) -> 'ok' | 'down' (never arrives) | 'lost' (saved, reply lost). */
  S.post = async body => {
    const mode = S.mode(body);
    S.calls.push({ body: JSON.parse(JSON.stringify(body)), mode });
    if (mode === 'down') throw new TypeError('Failed to fetch');
    const result = answer(body);
    if (mode === 'lost') throw new TypeError('Failed to fetch');
    return JSON.parse(JSON.stringify(result));
  };
  /** The manager's closing: refused while a device may hold unsent sales. */
  S.close = () => { if ([...S.devices.values()].some(d => d.state === 'register')) return false; S.shift = false; return true; };
  return S;
}
