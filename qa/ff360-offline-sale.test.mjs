// Run: node --test qa/ff360-offline-sale.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { createOfflineQueue, memoryStore } from '../scripts/ff360-offline-queue.mjs';
import { offlineItems, buildSale, saleTransport, saleSheet, weakPin, hasPin, setPin, checkPin, PIN_WAIT_MS } from '../scripts/ff360-offline-sale.mjs';
import { sheetModel } from '../pos/print/sheet-model.mjs';
import { createServer, catalog, IDS, HASH, NOTES } from './ff360-offline-sale-server.mjs';

const { catalog: c, rows } = catalog();
const items = offlineItems(c, rows);
const prepared = { items, business_day: IDS.day, catalog_hash: HASH };
const cash = { method: 'cash' };
const cart = [{ option_id: 'm1', note: '', qty: 2 }, { option_id: 'b1', note: NOTES[1], qty: 1 }];
const scope = { employee_id: IDS.employee, branch_id: IDS.branch, shift_id: IDS.shift, desk_id: IDS.desk, session_id: IDS.session };
function device(server, { store = memoryStore(), deviceId = 'POS-0000000A', active = () => scope, clock = { t: 1e12 } } = {}) {
  const queue = createOfflineQueue({ store, deviceId, kinds: ['sale'], now: () => clock.t, getScope: async () => active(), transport: saleTransport({ post: server.post, sameSession: async s => active()?.employee_id === s.employee_id }) });
  return { queue, store, clock, sell: (x = cart, pay = cash) => queue.enqueue({ kind: 'sale', payload: buildSale(prepared, x, pay) }) };
}
const settle = async (d, rounds = 12) => { for (let i = 0; i < rounds; i++) { d.clock.t += 120000; if ((await d.queue.flush()).status === 'idle') return; } };
const whole = s => { // every invoice is paid exactly once in full, and no draft is left without its invoice
  assert.equal(s.invoices.size, s.drafts.size);
  for (const i of s.invoices.values()) assert.deepEqual([...s.collections.values()].filter(x => x.invoice === i.id).map(x => x.amount), [i.total]);
};

test('only provable items are offered', () => {
  assert.equal(items.length, 28); // 25 plain + 3 burgers; the unavailable one and the addition are out
  assert.ok(!items.some(i => ['m26', 'a1'].includes(i.option_id)));
  assert.deepEqual([...items.find(i => i.option_id === 'b2').notes], NOTES);
  const wrong = rows.map(r => (r.ff360_options[0] === 'm3' ? { ...r, price: '1' } : r)).concat({ ...rows[3] });
  const fewer = offlineItems(c, wrong).map(i => i.option_id);
  assert.ok(!fewer.includes('m3') && !fewer.includes('m4')); // a different price, a double match
  assert.throws(() => offlineItems({ ...c, version: 'V13' }, rows), { code: 'CATALOG' });
  assert.throws(() => offlineItems(c, []), { code: 'CATALOG' });
});

test('a sale is priced from the prepared list and paid in full', () => {
  const s = buildSale(prepared, cart, { method: 'wallet', reference: ' QA-7 ' });
  assert.equal(s.total, String(2 * 550 + 1501));
  assert.equal(s.external_ref, 'QA-7');
  assert.equal(new Set([s.draft_request, s.invoice_request, s.collect_request]).size, 3);
  assert.equal(buildSale(prepared, cart, { method: 'cash', reference: 'ignored' }).external_ref, null);
  for (const bad of [[], [{ option_id: 'zz', note: '', qty: 1 }], [{ option_id: 'm1', note: '', qty: 0 }], [{ option_id: 'm1', note: '', qty: 1.5 }], [{ option_id: 'b1', note: '', qty: 1 }], [cart[0], cart[0]], Array.from({ length: 51 }, () => cart[0])])
    assert.throws(() => buildSale(prepared, bad, cash), { code: 'CART' });
  for (const bad of [null, { method: 'card' }, { method: 'bank' }, { method: 'bank', reference: 'a\nb' }, { method: 'wallet', reference: 'x'.repeat(161) }])
    assert.throws(() => buildSale(prepared, cart, bad), { code: 'PAYMENT' });
});

test('30 minutes without network on two devices: 50 sales, none lost, none twice', async () => {
  const server = createServer();
  let seed = 7, down = true;
  const random = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
  const seen = new Set();
  server.mode = () => { const m = down ? 'down' : random() < 0.2 ? 'down' : random() < 0.3 ? 'lost' : 'ok'; seen.add(m); return m; };
  const devices = [device(server), device(server, { deviceId: 'POS-0000000B' })];
  for (let i = 0; i < 50; i++) await devices[i % 2].sell([{ option_id: 'm' + (1 + i % 20), note: '', qty: 1 + i % 3 }], i % 4 ? cash : { method: 'wallet', reference: 'QA-' + i });
  for (const d of devices) assert.equal((await d.queue.flush()).status, 'offline');
  assert.equal(server.invoices.size, 0);
  down = false;
  for (let i = 0; i < 400; i++) for (const d of devices) { d.clock.t += 120000; await d.queue.flush(); }
  assert.deepEqual([...seen].sort(), ['down', 'lost', 'ok']);
  assert.equal(server.invoices.size, 50);
  whole(server);
  let sold = 0;
  for (const d of devices) for (const r of await d.queue.list()) { assert.equal(r.state, 'done'); assert.equal(server.invoices.get(r.payload.invoice_request).id, r.server_id); sold += Number(r.payload.total); }
  assert.equal([...server.collections.values()].reduce((n, x) => n + x.amount, 0), sold);
});

test('a lost reply at any step is finished with the same ids', async () => {
  for (const step of ['cashier_pos_draft_save', 'invoice_issue', 'collect']) {
    const server = createServer(), d = device(server);
    let lost = 0;
    server.mode = b => ((b.command || b.action) === step && !lost++ ? 'lost' : 'ok');
    await d.sell();
    assert.equal((await d.queue.flush()).status, 'offline', step);
    await settle(d);
    assert.equal((await d.queue.list())[0].state, 'done', step);
    assert.equal(server.invoices.size, 1);
    whole(server);
  }
});

test('the menu or the shift changed after a lost reply: what the server saved is found, not repeated', async () => {
  const server = createServer(), d = device(server);
  let lost = 0;
  server.mode = b => (b.action === 'cashier_pos_draft_save' && !lost++ ? 'lost' : 'ok');
  await d.sell();
  await d.queue.flush();
  server.hash = 'b'.repeat(64);
  await settle(d);
  assert.equal((await d.queue.list())[0].state, 'done');
  whole(server);

  const late = createServer(), e = device(late);
  late.mode = b => (b.command === 'collect' && !late.done ? (late.done = true, 'lost') : 'ok');
  await e.sell();
  await e.queue.flush();
  late.shift = false;
  await settle(e);
  assert.equal((await e.queue.list())[0].state, 'done');
  whole(late);
});

test('a refused sale goes to review and is never sent again by itself', async () => {
  for (const change of [s => { s.hash = 'b'.repeat(64); }, s => { s.shift = false; }, s => { s.gate = false; }]) {
    const server = createServer(), d = device(server);
    await d.sell();
    change(server);
    await settle(d);
    const [r] = await d.queue.list();
    assert.equal(r.state, 'conflict');
    const calls = server.calls.length;
    await settle(d);
    assert.equal(server.calls.length, calls);
    assert.equal(server.invoices.size, 0);
    assert.equal((await d.queue.summary()).needs_review, 1);
  }
});

test('an unanswered lookup keeps the sale waiting', async () => {
  const server = createServer(), d = device(server);
  await d.sell();
  server.hash = 'b'.repeat(64);
  server.mode = b => (b.action === 'cashier_pos_draft_review' ? 'down' : 'ok');
  assert.equal((await d.queue.flush()).status, 'offline');
  assert.equal((await d.queue.list())[0].state, 'pending');
});

test('another cashier never sends or sees it; signing out in the middle stops before the next step', async () => {
  const server = createServer(), store = memoryStore();
  let who = scope;
  const d = device(server, { store, active: () => who });
  await d.sell();
  who = { ...scope, employee_id: IDS.branch, session_id: IDS.shift };
  assert.equal((await d.queue.flush()).sent, 0);
  assert.deepEqual(await d.queue.list(), []);
  assert.equal((await d.queue.summary()).other_scope_unsent, 1);
  assert.equal(server.calls.length, 0);
  who = scope;
  server.mode = b => { if (b.action === 'cashier_pos_draft_save') who = null; return 'ok'; };
  await d.queue.flush();
  assert.equal(server.invoices.size, 0);
  who = scope; server.mode = () => 'ok';
  await settle(d);
  assert.equal((await d.queue.list())[0].state, 'done');
  whole(server);
});

test('the PIN: weak ones refused, wrong tries counted before the answer, wait after 5, gone after 10', async () => {
  for (const bad of ['', '12345', '1234567', 'abcdef', '111111', '121212', '123456', '654321', '890123', '123123', '٤٨٢٩١٥']) assert.ok(weakPin(bad), bad);
  const kept = new Map(), storage = { getItem: k => kept.get(k) ?? null, setItem: (k, v) => kept.set(k, String(v)) }, me = IDS.employee, other = IDS.session;
  assert.equal(await checkPin(storage, me, '482915', 0), 'gone');
  await assert.rejects(setPin(storage, me, '123456'), { code: 'PIN_WEAK' });
  await setPin(storage, me, '482915'); await setPin(storage, other, '739164');
  assert.ok(![...kept.values()].join().includes('482915'));
  assert.equal(await checkPin(storage, me, '482915', 1e12), 'ok');
  assert.equal(await checkPin(storage, me, '739164', 1e12), 'wrong'); // another cashier's PIN
  const cut = checkPin(storage, me, '000000', 1e12); assert.equal(JSON.parse([...kept.values()][0]).of[me].fails, 2); await cut; // counted first
  assert.equal(await checkPin(storage, me, '482915', 1e12), 'ok');
  const tries = []; for (let i = 0; i < 6; i++) tries.push(await checkPin(storage, me, '000000', 1e12)); assert.deepEqual(tries, ['wrong', 'wrong', 'wrong', 'wrong', 'wait', 'wait']);
  assert.equal(await checkPin(storage, me, '482915', 1e12 + PIN_WAIT_MS - 1), 'wait'); // the right one waits too
  assert.equal(await checkPin(storage, me, '482915', 0), 'wait'); assert.equal(await checkPin(storage, me, '482915', PIN_WAIT_MS), 'ok'); // a clock set back never waits longer than once
  let last; for (let i = 0, t = 2e12; i < 10; i++, t += PIN_WAIT_MS) last = await checkPin(storage, me, '000000', t);
  assert.equal(last, 'gone'); assert.ok(!hasPin(storage, me) && hasPin(storage, other));
});

test('the provisional slip says so and prints whole on both widths', async () => {
  const d = device(createServer());
  const r = await d.sell(cart, { method: 'bank', reference: 'QA-REF' });
  const s = saleSheet(r, 'فرع الاختبار');
  const m = sheetModel(s);
  assert.match(m.subtitle, /مؤقت — ليس فاتورة رسمية/);
  assert.equal(m.meta[0].value, 'POS-0000000A-000001');
  assert.deepEqual(m.lines.map(x => [x.quantity, x.amount]), [['2', '1100'], ['1', '1501']]);
  assert.deepEqual(m.totals.map(x => x.value), ['2601 ر.ي', '2601 ر.ي', 'QA-REF']);
});
