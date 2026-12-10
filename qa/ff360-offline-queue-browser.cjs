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
window.makeQueue = (deviceId) => Q.createOfflineQueue({
  store: Q.indexedDbStore({ name: 'ff360-offline-qa' }),
  deviceId,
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
  const server = new Map(); let online = false, duplicates = 0, posts = 0;
  await context.route(ORIGIN + '/**', async route => {
    const url = new URL(route.request().url());
    if (url.pathname === '/' ) return route.fulfill({ status: 200, contentType: 'text/html', body: page });
    if (url.pathname === '/ff360-offline-queue.mjs') return route.fulfill({ status: 200, contentType: 'text/javascript', body: moduleSource });
    if (url.pathname === '/api/send') {
      posts++;
      if (!online) return route.abort('internetdisconnected');
      const cmd = JSON.parse(route.request().postData());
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
  assert.deepEqual(errors, []);
  console.log(`PASS offline queue in Chromium: IndexedDB persistence across reload, per-device numbering, two-tab Web Lock (posts=${posts}, stored=${server.size}, duplicates=${duplicates})`);
  await browser.close();
})().catch(e => { console.error(e); process.exit(1); });
