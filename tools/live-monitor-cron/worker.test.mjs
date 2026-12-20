import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import worker, { dispatch, DISPATCH_URL } from './worker.mjs';

const TOKEN = 'github_pat_' + 'A1b2_'.repeat(16);
const reply = (status) => async (url, init) => { reply.last = { url, init }; return new Response(null, { status }); };

test('dispatches the live monitor workflow on main with the token as bearer', async () => {
  assert.equal(await dispatch({ GH_MONITOR_DISPATCH_TOKEN: TOKEN }, reply(204)), 'dispatched');
  const { url, init } = reply.last;
  assert.equal(url, 'https://api.github.com/repos/freshfriesw-droid/FreshFries-Web/actions/workflows/ff360-live-monitor.yml/dispatches');
  assert.equal(url, DISPATCH_URL);
  assert.equal(init.method, 'POST');
  assert.equal(init.redirect, 'error');
  assert.ok(init.signal instanceof AbortSignal);
  assert.equal(init.headers.Authorization, `Bearer ${TOKEN}`);
  assert.equal(init.headers['X-GitHub-Api-Version'], '2022-11-28');
  assert.deepEqual(JSON.parse(init.body), { ref: 'main' });
});

test('any answer other than 204 fails the invocation without echoing the token', async () => {
  for (const status of [200, 201, 301, 401, 403, 404, 422, 500]) {
    await assert.rejects(dispatch({ GH_MONITOR_DISPATCH_TOKEN: TOKEN }, reply(status)), (e) => {
      assert.match(e.message, new RegExp(`answered ${status}$`));
      assert.ok(!e.message.includes(TOKEN));
      return true;
    });
  }
});

test('a network error fails the invocation and the message carries no token or URL detail', async () => {
  const boom = async () => { throw new TypeError(`connect failed with ${TOKEN}`); };
  await assert.rejects(dispatch({ GH_MONITOR_DISPATCH_TOKEN: TOKEN }, boom), (e) => {
    assert.equal(e.message, 'live monitor dispatch: request failed (TypeError)');
    return true;
  });
});

test('missing, empty or classic tokens are refused before any request', async () => {
  let called = false;
  const spy = async () => { called = true; return new Response(null, { status: 204 }); };
  for (const env of [undefined, {}, { GH_MONITOR_DISPATCH_TOKEN: '' }, { GH_MONITOR_DISPATCH_TOKEN: 'ghp_' + 'a'.repeat(36) },
    { GH_MONITOR_DISPATCH_TOKEN: 'github_pat_short' }, { GH_MONITOR_DISPATCH_TOKEN: `${TOKEN}\nX-Injected: 1` }, { GH_MONITOR_DISPATCH_TOKEN: 42 }]) {
    await assert.rejects(dispatch(env, spy), /GH_MONITOR_DISPATCH_TOKEN missing or not a fine-grained token/);
  }
  assert.equal(called, false);
});

test('the Worker serves nothing over HTTP', async () => {
  const res = await worker.fetch(new Request('https://example.invalid/anything'));
  assert.equal(res.status, 404);
  assert.equal(await res.text(), 'Not found');
});

test('scheduled handler propagates failure so Cloudflare records the run as failed', async () => {
  const real = globalThis.fetch;
  globalThis.fetch = reply(403);
  try {
    await assert.rejects(worker.scheduled({ cron: '17,41 * * * *' }, { GH_MONITOR_DISPATCH_TOKEN: TOKEN }, {}), /answered 403/);
    globalThis.fetch = reply(204);
    await worker.scheduled({ cron: '17,41 * * * *' }, { GH_MONITOR_DISPATCH_TOKEN: TOKEN }, {});
  } finally {
    globalThis.fetch = real;
  }
});

test('wrangler config: separate Worker, no public surface, cron only', () => {
  const raw = readFileSync(new URL('./wrangler.jsonc', import.meta.url), 'utf8');
  const cfg = JSON.parse(raw.replace(/^\s*\/\/.*$/gm, ''));
  assert.equal(cfg.name, 'ff360-live-monitor-cron');
  assert.notEqual(cfg.name, 'freshfries-web');
  assert.equal(cfg.main, 'worker.mjs');
  assert.equal(cfg.workers_dev, false);
  assert.equal(cfg.preview_urls, false);
  for (const key of ['routes', 'route', 'assets', 'vars', 'kv_namespaces', 'd1_databases', 'r2_buckets', 'services']) assert.ok(!(key in cfg), key);
  assert.deepEqual(cfg.triggers, { crons: ['17,41 * * * *'] });
  assert.ok(!/github_pat_|ghp_/.test(raw));
});

test('the monitor workflow still accepts workflow_dispatch and stays read-only', () => {
  const wf = readFileSync(new URL('../../.github/workflows/ff360-live-monitor.yml', import.meta.url), 'utf8');
  assert.match(wf, /^\s{2}workflow_dispatch:\s*$/m);
  assert.match(wf, /^permissions:\n\s{2}contents: read\n/m);
});
