import test from 'node:test';
import assert from 'node:assert/strict';
import { percentile, median, jitter, summarize, measureTarget, successful } from './stats.mjs';
import { TARGETS } from './targets.mjs';

test('median handles odd, even and empty inputs', () => {
  assert.equal(median([5, 1, 3]), 3);
  assert.equal(median([4, 1, 3, 2]), 2.5);
  assert.equal(median([]), null);
});

test('percentile uses nearest rank', () => {
  const v = Array.from({ length: 20 }, (_, i) => i + 1);
  assert.equal(percentile(v, 95), 19);
  assert.equal(percentile(v, 100), 20);
  assert.equal(percentile([7], 95), 7);
  assert.equal(percentile([], 95), null);
  assert.throws(() => percentile([1], 0), RangeError);
});

test('jitter is the mean absolute successive difference', () => {
  assert.equal(jitter([100, 110, 100, 130]), (10 + 10 + 30) / 3);
  assert.equal(jitter([50]), null);
});

test('summarize counts nulls and invalid values as failures', () => {
  const s = summarize([100, null, 120, Number.NaN, 110, -1]);
  assert.equal(s.sent, 6);
  assert.equal(s.ok, 3);
  assert.equal(s.lost, 3);
  assert.equal(s.failPct, 50);
  assert.equal(s.median, 110);
  assert.equal(s.min, 100);
  assert.equal(s.max, 120);
  assert.deepEqual(successful([1, null, 2]), [1, 2]);
});

test('summarize of all-lost run has null statistics', () => {
  const s = summarize([null, null]);
  assert.equal(s.failPct, 100);
  assert.equal(s.median, null);
  assert.equal(s.p95, null);
  assert.equal(s.jitter, null);
});

test('measureTarget drops warm-ups, times requests and treats failures and timeouts as unreachable', async () => {
  let clock = 0;
  const durations = [999, 999, 40, 60, 'fail', 6000, 50];
  let call = 0;
  const seenUrls = [];
  const fetchImpl = async (url, opts) => {
    seenUrls.push(url);
    assert.equal(opts.mode, 'no-cors');
    assert.equal(opts.cache, 'no-store');
    assert.equal(opts.credentials, 'omit');
    const d = durations[call++];
    if (d === 'fail') throw new TypeError('network');
    clock += d;
    return {};
  };
  const r = await measureTarget('https://example.test/ping', {
    count: 5, warmup: 2, timeoutMs: 5000, fetchImpl, now: () => clock,
  });
  assert.equal(call, 7);
  assert.deepEqual(r.samples, [40, 60, null, null, 50]);
  assert.equal(r.summary.lost, 2);
  assert.equal(r.summary.median, 50);
  assert.equal(new Set(seenUrls).size, 7, 'every request is cache-busted');
});

test('targets are HTTPS, unique and carry no credentials', () => {
  const urls = TARGETS.map((t) => t.url);
  assert.equal(new Set(urls).size, urls.length);
  for (const t of TARGETS) {
    const u = new URL(t.url);
    assert.equal(u.protocol, 'https:');
    assert.equal(u.username + u.password, '');
    assert.ok(!/key|token|secret/i.test(u.search), `${t.id} has no credential in its query`);
    assert.ok(t.label && t.group, `${t.id} is labelled`);
  }
});
