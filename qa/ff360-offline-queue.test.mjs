// Synthetic tests for scripts/ff360-offline-queue.mjs. No network, no real data.
// A fake server reproduces the idempotency contract of the existing F7 cores:
// same request_id + same payload -> same id; same request_id + changed payload -> 23505.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createOfflineQueue as create, memoryStore, classifyError, STATES, normalizeScope } from '../scripts/ff360-offline-queue.mjs';

// Synthetic scopes (employee, branch, shift, desk). Tests that do not care use SCOPE_A.
// Every lease carries a session id (required); records keep only the four scope fields.
const SCOPE_A = { employee_id: 'emp-a', branch_id: 'br-1', shift_id: 'sh-1', desk_id: 'desk-1', session_id: 's-a' };
const SCOPE_B = { employee_id: 'emp-b', branch_id: 'br-1', shift_id: 'sh-2', desk_id: 'desk-1', session_id: 's-b' };
const createOfflineQueue = opts => create({ getScope: () => SCOPE_A, ...opts });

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
  assert.deepEqual(await q.summary(), { device_id: 'KH-D1', pending: 0, sending: 0, done: 1, conflict: 1, rejected: 0, blocked: 1, void_local: 0, needs_review: 2, other_scope_unsent: 0 });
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

test('scope is captured at enqueue and required; dependencies cannot cross scopes', async () => {
  let active = null;
  const store = memoryStore();
  const q = create({ store, transport: fakeServer().transport, deviceId: 'SH-D1', uuid, getScope: () => active });
  await assert.rejects(q.enqueue({ kind: 'invoice', payload: {} }), { code: 'AUTH_REQUIRED' });
  active = { ...SCOPE_A, desk_id: undefined };
  const inv = await q.enqueue({ kind: 'invoice', payload: {} });
  assert.deepEqual(inv.scope, { employee_id: 'emp-a', branch_id: 'br-1', shift_id: 'sh-1', desk_id: '' });
  active = SCOPE_B;
  await assert.rejects(q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id } }, dependsOn: [inv.id] }), { code: 'SCOPE_MISMATCH' });
  // Another scope's command is reported as missing: its existence is not disclosed.
  await assert.rejects(q.voidLocal(inv.id, 'ليس من حقي إلغاؤها'), { code: 'NOT_FOUND' });
  assert.throws(() => normalizeScope({ employee_id: 'a b', branch_id: 'x', shift_id: 'y' }), { code: 'INVALID_SCOPE' });
  assert.throws(() => create({ store, transport: fakeServer().transport, deviceId: 'SH-D1' }), { code: 'INVALID_SCOPE_SOURCE' });
});

test('shared device: another employee\'s queue is never replayed under the current session', async () => {
  const store = memoryStore(), s = fakeServer(), c = clock();
  let active = SCOPE_A;
  const seen = [];
  const transport = { send: async cmd => { seen.push([cmd.request_id, cmd.scope.employee_id]); return s.transport.send(cmd); } };
  const q = create({ store, transport, deviceId: 'SH-D2', uuid, now: c.now, getScope: () => active });
  s.state.online = false;
  const a1 = await q.enqueue({ kind: 'invoice', payload: { total: 11 } });
  await q.enqueue({ kind: 'invoice', payload: { total: 12 } });
  assert.equal((await q.flush()).status, 'offline');
  // Employee A leaves; employee B signs in on the same device and sells.
  active = SCOPE_B; s.state.online = true;
  const b1 = await q.enqueue({ kind: 'invoice', payload: { total: 21 } });
  assert.deepEqual(await q.flush(), { status: 'idle', sent: 1 });
  assert.deepEqual(seen.filter(([, e]) => e === 'emp-a').map(([id]) => id), [a1.id], 'only the attempt made under A, never under B');
  assert.ok(seen.every(([id, e]) => e === (id === b1.id ? 'emp-b' : 'emp-a')), 'each command carries its own scope');
  const sb = await q.summary();
  assert.equal(sb.done, 1); assert.equal(sb.other_scope_unsent, 2);
  // Verified through the store (test only): the cashier-facing list never shows A's records to B.
  assert.deepEqual((await store.all()).filter(r => r.scope.employee_id === 'emp-a').map(r => r.state), [STATES.PENDING, STATES.PENDING]);
  assert.deepEqual((await q.list()).map(r => r.scope.employee_id), ['emp-b']);
  // A signs back in: A's commands go, with the same request ids, once each.
  active = SCOPE_A;
  await drain(q, c);
  assert.equal(s.rows.invoice.size, 3);
  assert.ok((await store.all()).every(r => r.state === STATES.DONE));
});

test('scope switch during a flush: stops before the next send; interrupted request resumes under its owner only', async () => {
  const store = memoryStore(), s = fakeServer(), c = clock();
  let active = SCOPE_A, sends = 0;
  const transport = { send: async cmd => {
    sends++;
    if (sends === 2) { active = SCOPE_B; throw Object.assign(new TypeError('Failed to fetch')); } // switch while in flight, reply lost
    return s.transport.send(cmd);
  } };
  const q = create({ store, transport, deviceId: 'SH-D3', uuid, now: c.now, getScope: () => active });
  for (let i = 0; i < 4; i++) await q.enqueue({ kind: 'invoice', payload: { i } });
  const r = await q.flush();
  assert.equal(r.status, 'offline');
  assert.equal(sends, 2);
  // Under B nothing of A's is sent, and nothing changes.
  const before = JSON.stringify(await store.all());
  assert.deepEqual(await q.flush(), { status: 'idle', sent: 0 });
  assert.equal(JSON.stringify(await store.all()), before);
  // Switch that happens after a successful reply: recorded, then the loop stops.
  active = SCOPE_A; c.advance(61000);
  const t2 = { send: async cmd => { const out = await s.transport.send(cmd); active = SCOPE_B; return out; } };
  const q2 = create({ store, transport: t2, deviceId: 'SH-D3', uuid, now: c.now, getScope: () => active });
  assert.deepEqual(await q2.flush(), { status: 'scope_changed', sent: 1 });
  active = SCOPE_A;
  await drain(q, c);
  assert.equal(s.rows.invoice.size, 4, 'no loss, no duplicate');
  // Signed out entirely: flush does nothing.
  active = null;
  assert.deepEqual(await q.flush(), { status: 'auth_required', sent: 0 });
});

test('transport refusing a session/scope mismatch keeps the command pending and stops', async () => {
  const q = createOfflineQueue({ store: memoryStore(), transport: { send: async () => { throw Object.assign(new Error('scope'), { code: 'SCOPE_MISMATCH' }); } }, deviceId: 'SH-D4', uuid });
  await q.enqueue({ kind: 'invoice', payload: {} });
  assert.deepEqual(await q.flush(), { status: 'auth_required', sent: 0 });
  assert.equal((await q.list())[0].state, STATES.PENDING);
});

test('local cancellation of a dependency chain is atomic: an injected crash leaves every command unchanged', async () => {
  let armed = true;
  const store = memoryStore({ fault: i => { if (armed && i === 1) throw Object.assign(new Error('power loss'), { code: 'CRASH' }); } });
  const q = createOfflineQueue({ store, transport: fakeServer().transport, deviceId: 'SH-D5', uuid });
  const inv = await q.enqueue({ kind: 'invoice', payload: { total: 40 } });
  const col = await q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id }, amount: 40 }, dependsOn: [inv.id] });
  const col2 = await q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id }, amount: 1 }, dependsOn: [inv.id] });
  await assert.rejects(q.voidLocal(inv.id, 'إلغاء قبل الإرسال'), { code: 'CRASH' });
  assert.ok((await q.list()).every(r => r.state === STATES.PENDING && !r.void_reason), 'no partly cancelled set');
  armed = false;
  assert.deepEqual(await q.voidLocal(inv.id, 'إلغاء قبل الإرسال'), [inv.id, col.id, col2.id]);
  assert.ok((await q.list()).every(r => r.state === STATES.VOID_LOCAL));
  // Compare-and-set: if any member changed since it was read, nothing is written.
  const s2 = memoryStore();
  const q2 = createOfflineQueue({ store: s2, transport: fakeServer().transport, deviceId: 'SH-D6', uuid });
  const x = await q2.enqueue({ kind: 'invoice', payload: {} });
  const y = await q2.enqueue({ kind: 'collection', payload: { invoice: { $ref: x.id } }, dependsOn: [x.id] });
  await s2.update(y.id, { state: STATES.SENDING, attempts: 1 });
  await assert.rejects(s2.updateMany([
    { id: x.id, expect: { state: STATES.PENDING, attempts: 0 }, patch: { state: STATES.VOID_LOCAL } },
    { id: y.id, expect: { state: STATES.PENDING, attempts: 0 }, patch: { state: STATES.VOID_LOCAL } }
  ]), { code: 'CHANGED_CONCURRENTLY' });
  assert.equal((await q2.list())[0].state, STATES.PENDING, 'first member untouched');
});

// A store whose reads can be paused, to change the session in the middle of an operation.
function gatedStore() {
  const inner = memoryStore();
  let gate = null;
  const pause = () => { let open; const p = new Promise(r => { open = r; }); gate = { p, reached: null }; gate.reachedP = new Promise(r => { gate.reached = r; }); return { reached: gate.reachedP, open: () => { gate = null; open(); } }; };
  const store = { ...inner, all: async () => { const g = gate; if (g) { g.reached(); await g.p; } return inner.all(); } };
  return { store, inner, pause };
}

test('list(): only the active scope, copies only; signed out or switched mid-read -> nothing', async () => {
  const { store, inner, pause } = gatedStore();
  let active = SCOPE_A;
  const q = create({ store, transport: fakeServer().transport, deviceId: 'LS-D1', uuid, getScope: () => active });
  await q.enqueue({ kind: 'invoice', payload: { note: 'A only' } });
  active = SCOPE_B;
  await q.enqueue({ kind: 'invoice', payload: { note: 'B only' } });
  const mineB = await q.list();
  assert.deepEqual(mineB.map(r => [r.scope.employee_id, r.payload.note]), [['emp-b', 'B only']]);
  assert.ok(!JSON.stringify(mineB).includes('A only'), 'no other-scope payload disclosed');
  mineB[0].state = 'tampered';
  assert.equal((await inner.all()).find(r => r.scope.employee_id === 'emp-b').state, STATES.PENDING, 'list returns copies');
  const sum = await q.summary();
  assert.equal(sum.pending, 1); assert.equal(sum.other_scope_unsent, 1);
  active = null;
  assert.deepEqual(await q.list(), [], 'signed out: empty');
  // Account switch while the store read is in flight: nothing is returned.
  active = SCOPE_A;
  const g = pause();
  const pending = q.list();
  await g.reached; active = SCOPE_B; g.open();
  assert.deepEqual(await pending, []);
  // Same employee and shift, but a different sign-in session during the read.
  active = { ...SCOPE_A, session_id: 'sess-1' };
  const g2 = pause();
  const pending2 = q.list();
  await g2.reached; active = { ...SCOPE_A, session_id: 'sess-2' }; g2.open();
  assert.deepEqual(await pending2, []);
});

test('enqueue/void re-check the lease after the asynchronous lookup, right before writing', async () => {
  const { store, inner, pause } = gatedStore();
  let active = { ...SCOPE_A, session_id: 'sess-1' };
  const q = create({ store, transport: fakeServer().transport, deviceId: 'LS-D2', uuid, getScope: () => active });
  const inv = await q.enqueue({ kind: 'invoice', payload: { total: 5 } });
  // Account switch during enqueue's lookup: refused, nothing appended.
  let g = pause(); let op = q.enqueue({ kind: 'invoice', payload: { total: 6 } });
  await g.reached; active = SCOPE_B; g.open();
  await assert.rejects(op, { code: 'SCOPE_CHANGED' });
  assert.equal((await inner.all()).length, 1);
  // Same scope, new session (re-login) during enqueue: also refused.
  active = { ...SCOPE_A, session_id: 'sess-1' };
  g = pause(); op = q.enqueue({ kind: 'invoice', payload: { total: 7 } });
  await g.reached; active = { ...SCOPE_A, session_id: 'sess-2' }; g.open();
  await assert.rejects(op, { code: 'SCOPE_CHANGED' });
  assert.equal((await inner.all()).length, 1);
  // Sign-out during voidLocal's lookup: refused, the sale stays pending.
  active = { ...SCOPE_A, session_id: 'sess-2' };
  g = pause(); op = q.voidLocal(inv.id, 'إلغاء قبل الإرسال');
  await g.reached; active = null; g.open();
  await assert.rejects(op, { code: 'SCOPE_CHANGED' });
  assert.equal((await inner.all())[0].state, STATES.PENDING);
  // Under the new session of the same owner, the record is still theirs and can be voided.
  active = { ...SCOPE_A, session_id: 'sess-2' };
  assert.deepEqual(await q.voidLocal(inv.id, 'إلغاء قبل الإرسال'), [inv.id]);
  assert.equal(classifyError({ code: 'SCOPE_CHANGED' }), 'auth');
});

test('flush stops when the session changes during its read, before touching any record', async () => {
  const { store, inner, pause } = gatedStore();
  const s = fakeServer();
  let active = { ...SCOPE_A, session_id: 'sess-1' };
  const q = create({ store, transport: s.transport, deviceId: 'LS-D3', uuid, getScope: () => active });
  await q.enqueue({ kind: 'invoice', payload: { total: 9 } });
  const g = pause(); const op = q.flush();
  await g.reached; active = { ...SCOPE_A, session_id: 'sess-2' }; g.open();
  assert.deepEqual(await op, { status: 'scope_changed', sent: 0 });
  assert.equal(s.state.calls, 0);
  assert.equal((await inner.all())[0].state, STATES.PENDING);
  assert.deepEqual(await q.flush(), { status: 'idle', sent: 1 }, 'resumes under the new session of the same owner');
});

test('a scope without a verified session id is not a lease: treated as signed out', async () => {
  const store = memoryStore(), s = fakeServer();
  let active = SCOPE_A;
  const q = create({ store, transport: s.transport, deviceId: 'SS-D1', uuid, getScope: () => active });
  await q.enqueue({ kind: 'invoice', payload: { total: 1 } });
  const { session_id, ...noSession } = SCOPE_A;
  active = noSession;
  await assert.rejects(q.enqueue({ kind: 'invoice', payload: { total: 2 } }), { code: 'AUTH_REQUIRED' });
  assert.deepEqual(await q.flush(), { status: 'auth_required', sent: 0 });
  assert.deepEqual(await q.list(), []);
  assert.equal(s.state.calls, 0);
  active = { ...SCOPE_A, session_id: 'bad id!' };
  await assert.rejects(q.enqueue({ kind: 'invoice', payload: { total: 3 } }), { code: 'INVALID_SCOPE' });
  assert.equal((await store.all()).length, 1);
});

// Two dependent commands (invoice -> collection) plus an independent one. The invoice's
// reply is delayed; the account switches while it is in flight; the reply is a failure.
// The dispatched invoice's own outcome is recorded (a fact about that request_id), but
// nothing after it is touched under the obsolete lease.
for (const [label, reply] of [
  ['rejected', () => { throw Object.assign(new Error('bad'), { code: '22023' }); }],
  ['malformed receipt', () => ({})],
]) {
  test(`delayed ${label} + account switch: later records are not touched`, async () => {
    const store = memoryStore(), s = fakeServer();
    let active = SCOPE_A, release;
    const delayed = new Promise(r => { release = r; });
    const transport = { send: async cmd => {
      if (cmd.kind === 'invoice' && cmd.payload.total === 10) { await delayed; return reply(); }
      return s.transport.send(cmd);
    } };
    const q = create({ store, transport, deviceId: 'DF-D1', uuid, getScope: () => active });
    const inv = await q.enqueue({ kind: 'invoice', payload: { total: 10 } });
    const col = await q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id } }, dependsOn: [inv.id] });
    const other = await q.enqueue({ kind: 'invoice', payload: { total: 11 } });
    const op = q.flush();
    await new Promise(r => setTimeout(r, 5));
    active = SCOPE_B; release();
    assert.deepEqual(await op, { status: 'scope_changed', sent: 0 });
    const byId = new Map((await store.all()).map(r => [r.id, r]));
    assert.equal(byId.get(inv.id).state, label === 'rejected' ? STATES.REJECTED : STATES.CONFLICT, 'own outcome recorded');
    assert.equal(byId.get(col.id).state, STATES.PENDING, 'dependent not blocked under the obsolete lease');
    assert.equal(byId.get(other.id).state, STATES.PENDING, 'independent not sent');
    assert.equal(s.state.calls, 0);
    // Back under the owner's lease, the dependent is blocked as usual and the other one sent.
    active = SCOPE_A;
    assert.deepEqual(await q.flush(), { status: 'idle', sent: 1 });
    assert.equal((await store.all()).find(r => r.id === col.id).state, STATES.BLOCKED);
  });
}

test('dependency-failed state is written only while the original lease is still active', async () => {
  const store = memoryStore(), s = fakeServer();
  let active = SCOPE_A;
  const q = create({ store, transport: s.transport, deviceId: 'DF-D2', uuid, getScope: () => active });
  const inv = await q.enqueue({ kind: 'invoice', payload: { total: 12 } });
  const col = await q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id } }, dependsOn: [inv.id] });
  s.state.staleShift.add(inv.id);
  assert.deepEqual(await q.flush(), { status: 'idle', sent: 0 });
  assert.equal((await store.all()).find(r => r.id === col.id).state, STATES.BLOCKED, 'blocked under the owner lease');
  // Reset the dependent to pending, then switch the account right after flush's first two
  // lease reads (start + after the read), i.e. just before the dependency branch.
  await store.update(col.id, { state: STATES.PENDING, last_error: null });
  let reads = 0;
  const q2 = create({ store, transport: s.transport, deviceId: 'DF-D2', uuid, getScope: () => (++reads > 2 ? SCOPE_B : SCOPE_A) });
  assert.deepEqual(await q2.flush(), { status: 'scope_changed', sent: 0 });
  assert.equal((await store.all()).find(r => r.id === col.id).state, STATES.PENDING);
});
