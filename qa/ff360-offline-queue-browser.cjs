// Chromium check of the offline queue with real IndexedDB and Web Locks.
// Synthetic only: the "server" is a Playwright route on a fake origin; nothing leaves the machine.
// Run: node qa/ff360-offline-queue-browser.cjs
const { chromium } = require('playwright');
const fs = require('fs');
const path = require('path');
const assert = require('assert/strict');

const ORIGIN = 'https://offline-qa.invalid';
const moduleSource = fs.readFileSync(path.join(__dirname, '..', 'scripts', 'ff360-offline-queue.mjs'), 'utf8');
const page = `<!doctype html><meta charset="utf-8"><title>offline queue QA</title>
<script type="module">
import * as Q from './ff360-offline-queue.mjs';
window.Q = Q;
window.activeScope = { employee_id: 'emp-a', branch_id: 'br-1', shift_id: 'sh-1', desk_id: 'desk-1', session_id: 'qa-s-a' };
window.makeQueue = (deviceId, fault) => Q.createOfflineQueue({
  store: Q.indexedDbStore({ name: 'ff360-offline-qa', fault }),
  deviceId,
  getScope: () => window.activeScope,
  lock: Q.webLock('ff360-offline-queue:' + deviceId),
  transport: { async send(cmd) {
    const r = await fetch('/api/send', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(cmd) });
    if (!r.ok) { const e = await r.json().catch(() => ({})); throw Object.assign(new Error('send'), { code: e.code || 'NETWORK', status: r.status }); }
    return r.json();
  } }
});
window.ready = true;
</script>`;

(async () => {
  const browser = await chromium.launch(process.env.PW_CHANNEL ? { channel: process.env.PW_CHANNEL } : {});
  const context = await browser.newContext();
  const server = new Map(); const scopes = []; let online = false, duplicates = 0, posts = 0;
  await context.route(ORIGIN + '/**', async route => {
    const url = new URL(route.request().url());
    if (url.pathname === '/' ) return route.fulfill({ status: 200, contentType: 'text/html', body: page });
    if (url.pathname === '/ff360-offline-queue.mjs') return route.fulfill({ status: 200, contentType: 'text/javascript', body: moduleSource });
    if (url.pathname === '/api/send') {
      posts++;
      if (!online) return route.abort('internetdisconnected');
      const cmd = JSON.parse(route.request().postData());
      scopes.push(cmd.scope && cmd.scope.employee_id);
      const prior = server.get(cmd.request_id);
      if (prior) { duplicates++; if (JSON.stringify(prior.payload) !== JSON.stringify(cmd.payload)) return route.fulfill({ status: 409, json: { code: '23505' } }); }
      else { await new Promise(r => setTimeout(r, 15)); server.set(cmd.request_id, { id: 'srv-' + (server.size + 1), payload: cmd.payload }); }
      return route.fulfill({ status: 200, json: { server_id: server.get(cmd.request_id).id } });
    }
    return route.abort();
  });
  const errors = [];
  const open = async () => { const p = await context.newPage(); p.on('pageerror', e => errors.push(String(e))); await p.goto(ORIGIN + '/'); await p.waitForFunction('window.ready === true'); return p; };

  // 1. Queue while offline, then reload: everything persists and numbering continues.
  const p1 = await open();
  const first = await p1.evaluate(async () => {
    const q = makeQueue('QA-D1'); const out = [];
    for (let i = 0; i < 6; i++) {
      const inv = await q.enqueue({ kind: 'invoice', payload: { total: 100 + i } });
      await q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id }, method: 'cash', amount: 100 + i }, dependsOn: [inv.id] });
      out.push(inv.local_no);
    }
    const r = await q.flush();
    return { out, status: r.status };
  });
  assert.equal(first.status, 'offline');
  assert.deepEqual(first.out.slice(0, 2), ['QA-D1-000001', 'QA-D1-000003']);
  await p1.reload(); await p1.waitForFunction('window.ready === true');
  const persisted = await p1.evaluate(async () => {
    const q = makeQueue('QA-D1');
    const next = await q.enqueue({ kind: 'invoice', payload: { total: 7 } });
    return { count: (await q.list()).length, next: next.local_no };
  });
  assert.deepEqual(persisted, { count: 13, next: 'QA-D1-000013' });

  // 2. Back online; two tabs of the same device flush at the same moment.
  online = true;
  const p2 = await open();
  await Promise.all([p1, p2].map(p => p.evaluate(async () => {
    const q = makeQueue('QA-D1');
    for (let i = 0; i < 20; i++) { const r = await q.flush(); if (r.status === 'idle') return r; await new Promise(res => setTimeout(res, 1100)); }
    throw Error('not drained');
  })));
  const final = await p2.evaluate(async () => (await makeQueue('QA-D1').list()).map(r => r.state));
  assert.equal(final.length, 13);
  assert.ok(final.every(s => s === 'done'), final.join(','));
  assert.equal(server.size, 13, 'each command stored once on the server');
  assert.equal(duplicates, 0, 'the Web Lock kept the two tabs from sending the same command');
  assert.ok(scopes.every(e => e === 'emp-a'), 'every send carried its originating scope');

  // 3. Atomic local cancellation in real IndexedDB: a fault after the first write aborts the
  //    whole transaction; after a reload every command is still pending. Then it succeeds.
  const chain = await p1.evaluate(async () => {
    const q = makeQueue('QA-D2');
    const inv = await q.enqueue({ kind: 'invoice', payload: { total: 9 } });
    const c1 = await q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id }, amount: 4 }, dependsOn: [inv.id] });
    const c2 = await q.enqueue({ kind: 'collection', payload: { invoice: { $ref: inv.id }, amount: 5 }, dependsOn: [inv.id] });
    const crashing = makeQueue('QA-D2', i => { if (i === 1) throw Object.assign(new Error('power loss'), { code: 'CRASH' }); });
    let code = null;
    try { await crashing.voidLocal(inv.id, 'إلغاء قبل الإرسال'); } catch (e) { code = e.code; }
    return { code, ids: [inv.id, c1.id, c2.id] };
  });
  assert.equal(chain.code, 'CRASH');
  await p1.reload(); await p1.waitForFunction('window.ready === true');
  const afterCrash = await p1.evaluate(async () => (await makeQueue('QA-D2').list()).map(r => r.state + (r.void_reason ? '!' : '')));
  assert.deepEqual(afterCrash, ['pending', 'pending', 'pending'], 'no partly cancelled set survives a reload');
  const voided = await p1.evaluate(async id => { const q = makeQueue('QA-D2'); const out = await q.voidLocal(id, 'إلغاء قبل الإرسال'); return { out, states: (await q.list()).map(r => r.state) }; }, chain.ids[0]);
  assert.deepEqual(voided.out, chain.ids); assert.deepEqual(voided.states, ['void_local', 'void_local', 'void_local']);

  // 4. Shared device in the browser: employee A's unsent sale stays put while B is signed in.
  online = false;
  await p1.evaluate(async () => { const q = makeQueue('QA-D3'); await q.enqueue({ kind: 'invoice', payload: { total: 1 } }); await q.flush(); });
  online = true;
  const shared = await p1.evaluate(async () => {
    window.activeScope = { employee_id: 'emp-b', branch_id: 'br-1', shift_id: 'sh-2', desk_id: 'desk-1', session_id: 'qa-s-b' };
    const q = makeQueue('QA-D3');
    await q.enqueue({ kind: 'invoice', payload: { total: 2 } });
    const r = await q.flush();
    const listed = (await q.list()).map(x => x.scope.employee_id + ':' + x.state);
    // Test-only look at the raw store: A's sale is still there, untouched.
    const stored = (await Q.indexedDbStore({ name: 'ff360-offline-qa' }).all()).filter(x => x.device_id === 'QA-D3').map(x => x.scope.employee_id + ':' + x.state);
    window.activeScope = null;
    const signedOut = (await q.list()).length;
    return { r, summary: await q.summary(), listed, stored, signedOut };
  });
  assert.deepEqual(shared.r, { status: 'idle', sent: 1 });
  assert.deepEqual(shared.listed, ['emp-b:done'], 'B sees only their own commands');
  assert.deepEqual([...shared.stored].sort(), ['emp-a:pending', 'emp-b:done'], 'raw store order is by random key, so compare sorted');
  assert.equal(shared.signedOut, 0, 'signed out: empty list');
  assert.equal(shared.summary.other_scope_unsent, 1);
  assert.equal(scopes.filter(e => e === 'emp-b').length, 1);
  assert.deepEqual(errors, []);
  console.log(`PASS offline queue in Chromium: IndexedDB persistence across reload, per-device numbering, two-tab Web Lock (posts=${posts}, stored=${server.size}, duplicates=${duplicates}), atomic cancellation survives an injected fault and reload, scope-bound replay and scope-only list on a shared device`);
  await browser.close();
})().catch(e => { console.error(e); process.exit(1); });
