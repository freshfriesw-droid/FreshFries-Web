// Opens the published sale screen as a signed-in cashier would see it, with answers made up here. Nothing leaves the device.
// First opening: chooses the PIN and prepares the device. A later opening leaves the PIN and the sending to the test.
import('/scripts/ff360-offline-sale.mjs').then(async m => {
  const id = n => '00000000-0000-4000-8000-' + String(n).padStart(12, '0');
  const options = {}, rows = [];
  for (const [k, price] of [['m1', 550], ['m2', 600]]) {
    options[k] = { sku: 'QA-' + k, name: 'QA ' + k, price, available: true, requiresMeal: false };
    rows.push({ id: k, name: 'QA ' + k, price: String(price), active: true, ff360_sku: 'QA-' + k, ff360_options: [k] });
  }
  // One record per request, the same id for a repeated one, and the reply to the first invoice is lost.
  const kept = window.__qaServer = { ids: {}, calls: [], lost: 0 };
  const save = (kind, request, body) => {
    kept.calls.push(kind);
    const key = kind + ' ' + request, text = JSON.stringify(body), old = kept.ids[key];
    if (old && old.text !== text) throw Object.assign(new Error('changed'), { status: 409 });
    if (!old) kept.ids[key] = { id: id(100 + Object.keys(kept.ids).length), text, amount: body.payload?.amount };
    if (kind === 'invoice_issue' && !kept.lost++) throw new TypeError('reply lost');
    return { id: kept.ids[key].id };
  };
  const again = !!m.readReady(localStorage), host = document.createElement('div');
  document.body.append(host);
  m.mountOfflineSale(host, {
    context: () => ({ employee: id(1), session: id(again ? 5 : 2), branch_id: id(3), branch: 'QA', desk: 'qa_desk' }),
    post: async b => b.command === 'workspace' ? { gate_enabled: true, business_date: '2026-12-24', workspace: { shift: { id: id(4) } } }
      : b.action === 'cashier_pos_preview' ? { catalog_hash: 'a'.repeat(64) }
      : b.action === 'cashier_pos_draft_save' ? save('draft', b.request_id, b)
      : ['invoice_issue', 'collect'].includes(b.command) ? save(b.command, b.payload.request_id, b) : {},
    read: async () => ({ catalog: { version: 'V14', options, onionOptions: [] }, rows }),
    online: () => true, confirm: () => true, slipButtons: () => [],
  });
  if (again) { window.__qaReady = 'again'; return; }
  const field = n => host.querySelector('#ff360OfflinePin' + n);
  field('').value = field('2').value = '482915';
  host.querySelector('#ff360OfflinePinSave').click();
  for (let i = 0; i < 300 && !m.readReady(localStorage); i++) await new Promise(r => setTimeout(r, 100));
  window.__qaReady = m.readReady(localStorage) ? 'ready' : document.getElementById('ff360OfflineStatus').textContent;
}).catch(e => { window.__qaReady = 'failed ' + e.message; });
