// Prepares this device with the published sale code and answers made up here. Nothing leaves the device.
import('/scripts/ff360-offline-sale.mjs').then(async m => {
  const id = n => '00000000-0000-4000-8000-' + String(n).padStart(12, '0');
  const options = {}, rows = [];
  for (const [k, price] of [['m1', 550], ['m2', 600]]) {
    options[k] = { sku: 'QA-' + k, name: 'QA ' + k, price, available: true, requiresMeal: false };
    rows.push({ id: k, name: 'QA ' + k, price: String(price), active: true, ff360_sku: 'QA-' + k, ff360_options: [k] });
  }
  const host = document.createElement('div');
  document.body.append(host);
  m.mountOfflineSale(host, {
    context: () => ({ employee: id(1), session: id(2), branch_id: id(3), branch: 'QA', desk: 'qa_desk' }),
    post: async b => b.command === 'workspace' ? { gate_enabled: true, business_date: '2026-12-24', workspace: { shift: { id: id(4) } } }
      : b.action === 'cashier_pos_preview' ? { catalog_hash: 'a'.repeat(64) } : {},
    read: async () => ({ catalog: { version: 'V14', options, onionOptions: [] }, rows }),
    online: () => true, confirm: () => true, slipButtons: () => [],
  });
  const field = n => host.querySelector('#ff360OfflinePin' + n);
  field('').value = field('2').value = '482915';
  host.querySelector('#ff360OfflinePinSave').click();
  for (let i = 0; i < 300 && !m.readReady(localStorage); i++) await new Promise(r => setTimeout(r, 100));
  window.__qaReady = m.readReady(localStorage) ? 'ready' : document.getElementById('ff360OfflineStatus').textContent;
}).catch(e => { window.__qaReady = 'failed ' + e.message; });
