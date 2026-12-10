// Synthetic tests for scripts/ff360-offline-queue.mjs. No network, no real data.
// A fake server reproduces the idempotency contract of the existing F7 cores:
// same request_id + same payload -> same id; same request_id + changed payload -> 23505.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createOfflineQueue, memoryStore, classifyError, STATES } from '../scripts/ff360-offline-queue.mjs';

function fakeServer() {
  const rows = { invoice: new Map(), collection: new Map() };
  const state = { online: true, loseResponse: () => false, staleShift: new Set(), authExpired: false, calls: 0 };
  let n = 0;
  async function send({ kind, request_id, payload }) {
    state.calls++;
    if (!state.online) throw Object.assign(new TypeError('Failed to fetch'));
    if (state.authExpired) throw Object.assign(new Error('jwt'), { code: 'PGRST301', status: 401 });
    if (state.staleShift.has(request_id)) throw Object.assign(new Error('current open shift required'), { code: '55000' });
    const table = rows[kind];
    if (!table) throw Object.assign(new Error('unknown kind'), { code: '22023' });
    const prior = table.get(request_id);
    if (prior) {
      if (JSON.stringify(prior.payload) !== JSON.stringify(payload)) throw Object.assign(new Error('request conflict'), { code: '23505' });
    } else {
      if (kind === 'collection' && ![...rows.invoice.values()].some(i => i.id === payload.invoice)) throw Object.assign(new Error('invoice'), { code: '22023' });
      table.set(request_id, { id: kind + '-' + (++n), payload });
    }
    // Commit happened; the reply may still be lost on the way back.
    if (state.loseResponse(request_id)) throw Object.assign(new Error('socket hang up'), { code: 'NETWORK' });
    return { server_id: table.get(request_id).id };
  }
  return { rows, state, transport: { send } };
}

let counter = 0;
const uuid = () => {
  const h = (++counter).toString(16).padStart(12, '0');
  return `00000000-0000-4000-8000-${h}`;
};
const clock = () => { let t = Date.UTC(2026, 11, 10, 8); return { now: () => t, advance: ms => { t += ms; } }; };

async function drain(queue, c, max = 200) {
  for (let i = 0; i < max; i++) {
    const r = await queue.flush();
    if (r.status === 'idle') return r;
    c.advance(61000);
  }
  throw Error('queue did not drain');
}

test('per-device numbering is sequential, unique and survives a restart', async () => {
  const store = memoryStore(), s = fakeServer(), c = clock();
  const a = createOfflineQueue({ store, transport: s.transport, deviceId: 'CAIRO-D1', uuid, now: c.now });
  const r1 = await a.enqueue({ kind: 'invoice', payload: { total: '1500.00' } });
  const r2 = await a.enqueue({ kind: 'invoice', payload: { total: '700.00' } });
  const restarted = createOfflineQueue({ store, transport: s.transport, deviceId: 'CAIRO-D1', uuid, now: c.now });
  const r3 = await restarted.enqueue({ kind: 'invoice', payload: { total: '200.00' } });
  assert.deepEqual([r1.local_no, r2.local_no, r3.local_no], ['CAIRO-D1-000001', 'CAIRO-D1-000002', 'CAIRO-D1-000003']);
  const other = createOfflineQueue({ store, transport: s.transport, deviceId: 'CAIRO-D2', uuid, now: c.now });
  assert.equal((await other.enqueue({ kind: 'invoice', payload: {} })).local_no, 'CAIRO-D2-000001');
  assert.equal(new Set([r1.id, r2.id, r3.id]).size, 3);
});

test('outage on two devices: 50 invoices + 50 collections, lost replies and a crash -> 0 lost, 0 duplicated, totals equal', async () => {
  const store = memoryStore(), s = fakeServer(), c = clock();
  const devices = ['SAM-D1', 'SAM-D2'].map(deviceId => createOfflineQueue({ store, transport: s.transport, deviceId, uuid, now: c.now }));
  s.state.online = false;
  const expected = { invoice: 0, collection: 0 };
  for (let i = 0; i < 50; i++) {
    const q = devices[i % 2], amount = 500 + 25 * i;
    const inv = await q.enqueue({ kind: 'invoice', payload: { lines: [{ sku: 'FF-' + (i % 7), qty: 1 + (i % 3) }], total: amount } });
    await q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id }, method: 'cash', amount }, dependsOn: [inv.id] });
    expected.invoice += amount; expected.collection += amount;
    c.advance(36000); // 50 sales spread over a 30-minute outage
  }
  for (const q of devices) assert.equal((await q.flush()).status, 'offline');
  assert.equal(s.rows.invoice.size, 0);

  // Back online, but roughly one reply in three is lost after the server committed.
  s.state.online = true;
  let k = 0; s.state.loseResponse = () => (++k % 3 === 0);
  // Crash: a device dies after marking a command "sending" (state written, reply never processed).
  const victim = (await devices[0].list()).find(r => r.state === STATES.PENDING);
  await store.update(victim.id, { state: STATES.SENDING, attempts: 1 });

  for (const q of devices) await drain(q, c);
  s.state.loseResponse = () => false;

  const all = [...(await devices[0].list()), ...(await devices[1].list())];
  assert.equal(all.length, 100);
  assert.ok(all.every(r => r.state === STATES.DONE), 'every command confirmed');
  assert.equal(s.rows.invoice.size, 50, 'no lost or duplicated invoice');
  assert.equal(s.rows.collection.size, 50, 'no lost or duplicated collection');
  assert.equal([...s.rows.invoice.values()].reduce((t, r) => t + r.payload.total, 0), expected.invoice);
  assert.equal([...s.rows.collection.values()].reduce((t, r) => t + r.payload.amount, 0), expected.collection);
  // Every collection points at the server id of its own invoice.
  const serverIdByRequest = new Map(all.map(r => [r.id, r.server_id]));
  for (const r of all.filter(x => x.kind === 'collection')) {
    assert.equal(s.rows.collection.get(r.id).payload.invoice, serverIdByRequest.get(r.depends_on[0]));
  }
  assert.ok(s.state.calls > 100, 'retries actually happened');
});

test('a reused request_id with a changed payload is a conflict, never a second sale; dependents are blocked', async () => {
  const store = memoryStore(), s = fakeServer(), c = clock();
  const q = createOfflineQueue({ store, transport: s.transport, deviceId: 'KH-D1', uuid, now: c.now });
  const inv = await q.enqueue({ kind: 'invoice', payload: { total: 900 } });
  s.rows.invoice.set(inv.id, { id: 'invoice-x', payload: { total: 100 } }); // server already holds a different sale
  await q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id }, method: 'cash', amount: 900 }, dependsOn: [inv.id] });
  const later = await q.enqueue({ kind: 'invoice', payload: { total: 50 } });
  assert.equal((await q.flush()).status, 'idle');
  const [a, b, d] = await q.list();
  assert.equal(a.state, STATES.CONFLICT); assert.equal(a.last_error, '23505');
  assert.equal(b.state, STATES.BLOCKED);
  assert.equal(d.id, later.id); assert.equal(d.state, STATES.DONE, 'independent later sales still sync');
  assert.equal(s.rows.collection.size, 0);
  assert.deepEqual(await q.summary(), { device_id: 'KH-D1', pending: 0, sending: 0, done: 1, conflict: 1, rejected: 0, blocked: 1, void_local: 0, needs_review: 2 });
});

test('closed shift or new business day (55000) goes to review and is not retried', async () => {
  const store = memoryStore(), s = fakeServer(), c = clock();
  const q = createOfflineQueue({ store, transport: s.transport, deviceId: 'KH-D2', uuid, now: c.now });
  const inv = await q.enqueue({ kind: 'invoice', payload: { total: 300 } });
  s.state.staleShift.add(inv.id);
  await q.flush(); await q.flush();
  const [r] = await q.list();
  assert.equal(r.state, STATES.CONFLICT); assert.equal(r.last_error, '55000'); assert.equal(r.attempts, 1);
});

test('expired session keeps the command pending and stops; it resumes after login', async () => {
  const store = memoryStore(), s = fakeServer(), c = clock();
  const q = createOfflineQueue({ store, transport: s.transport, deviceId: 'KH-D3', uuid, now: c.now });
  await q.enqueue({ kind: 'invoice', payload: { total: 10 } });
  await q.enqueue({ kind: 'invoice', payload: { total: 20 } });
  s.state.authExpired = true;
  assert.equal((await q.flush()).status, 'auth_required');
  assert.deepEqual((await q.list()).map(r => r.state), [STATES.PENDING, STATES.PENDING]);
  s.state.authExpired = false;
  assert.deepEqual(await q.flush(), { status: 'idle', sent: 2 });
});

test('offline rules: refunds and vouchers refused, undeclared references refused, unknown dependency refused', async () => {
  const q = createOfflineQueue({ store: memoryStore(), transport: fakeServer().transport, deviceId: 'KH-D4', uuid });
  for (const kind of ['refund', 'voucher', 'approval', undefined]) await assert.rejects(q.enqueue({ kind, payload: {} }), { code: 'OFFLINE_KIND_NOT_ALLOWED' });
  const inv = await q.enqueue({ kind: 'invoice', payload: {} });
  await assert.rejects(q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id } } }), { code: 'INVALID_DEPENDENCY' });
  await assert.rejects(q.enqueue({ kind: 'collection', payload: {}, dependsOn: ['00000000-0000-4000-8000-ffffffffffff'] }), { code: 'INVALID_DEPENDENCY' });
  await assert.rejects(q.enqueue({ kind: 'invoice', payload: { x: { $ref: inv.id, extra: 1 } }, dependsOn: [inv.id] }), { code: 'INVALID_PAYLOAD' });
  await assert.rejects(q.enqueue({ kind: 'invoice', payload: { big: 'x'.repeat(40000) } }), { code: 'INVALID_PAYLOAD' });
  assert.throws(() => createOfflineQueue({ store: memoryStore(), transport: fakeServer().transport, deviceId: 'bad id' }), { code: 'INVALID_DEVICE' });
});

test('a sale cancelled before sync is voided with its collection; a sent sale cannot be voided locally', async () => {
  const s = fakeServer(), c = clock();
  const q = createOfflineQueue({ store: memoryStore(), transport: s.transport, deviceId: 'KH-D5', uuid, now: c.now });
  const inv = await q.enqueue({ kind: 'invoice', payload: { total: 40 } });
  const col = await q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id }, method: 'cash', amount: 40 }, dependsOn: [inv.id] });
  await assert.rejects(q.voidLocal(inv.id, 'x'), { code: 'INVALID_REASON' });
  assert.deepEqual(await q.voidLocal(inv.id, 'طلب العميل الإلغاء قبل التحضير'), [inv.id, col.id]);
  await assert.rejects(q.enqueue({ kind: 'collection', payload: {}, dependsOn: [inv.id] }), { code: 'DEPENDENCY_FAILED' });
  const kept = await q.enqueue({ kind: 'invoice', payload: { total: 60 } });
  await q.flush();
  assert.equal(s.rows.invoice.size, 1, 'voided sale never reached the server');
  await assert.rejects(q.voidLocal(kept.id, 'إلغاء بعد الإرسال'), { code: 'NOT_LOCAL' });
  // A command that was attempted (reply lost) may already exist on the server: no local void.
  s.state.online = false;
  const maybe = await q.enqueue({ kind: 'invoice', payload: { total: 5 } });
  await q.flush();
  await assert.rejects(q.voidLocal(maybe.id, 'قد يكون محفوظًا على الخادم'), { code: 'NOT_LOCAL' });
});

test('concurrent flush calls never send the same command twice in parallel', async () => {
  const store = memoryStore(), c = clock();
  let inFlight = 0, maxInFlight = 0, sends = 0;
  const transport = { async send({ request_id }) { inFlight++; maxInFlight = Math.max(maxInFlight, inFlight); sends++; await new Promise(r => setTimeout(r, 2)); inFlight--; return { server_id: 'srv-' + request_id }; } };
  const q = createOfflineQueue({ store, transport, deviceId: 'KH-D6', uuid, now: c.now });
  for (let i = 0; i < 10; i++) await q.enqueue({ kind: 'invoice', payload: { i } });
  await Promise.all([q.flush(), q.flush(), q.flush()]);
  assert.equal(maxInFlight, 1); assert.equal(sends, 10);
});

test('error classification', () => {
  assert.equal(classifyError(new TypeError('Failed to fetch')), 'retry');
  assert.equal(classifyError(Object.assign(new Error(), { name: 'AbortError' })), 'retry');
  assert.equal(classifyError({ code: '40001' }), 'retry');
  assert.equal(classifyError({ code: 'X', status: 503 }), 'retry');
  assert.equal(classifyError({ code: '42501' }), 'auth');
  assert.equal(classifyError({ code: 'PGRST301', status: 401 }), 'auth');
  assert.equal(classifyError({ code: '22023' }), 'rejected');
  assert.equal(classifyError({ code: '23505' }), 'conflict');
  assert.equal(classifyError({ code: '55000' }), 'conflict');
});

test('a malformed server reply is held for review, not guessed', async () => {
  const q = createOfflineQueue({ store: memoryStore(), transport: { send: async () => ({ ok: true }) }, deviceId: 'KH-D7', uuid });
  await q.enqueue({ kind: 'invoice', payload: {} });
  await q.flush();
  const [r] = await q.list();
  assert.equal(r.state, STATES.CONFLICT); assert.equal(r.last_error, 'INVALID_RESPONSE');
});
