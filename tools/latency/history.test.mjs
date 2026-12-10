import test from 'node:test';
import assert from 'node:assert/strict';
import { parseRuns, addRun, validRun, formatReport, MAX_RUNS, MEASUREMENT_NOTE, FIELD_ACCEPTANCE_NOTE } from './history.mjs';

const summary = { sent: 30, ok: 29, lost: 1, failPct: 3.3, min: 80, median: 120, p95: 300, max: 410, jitter: 12.5 };
const run = (over = {}) => ({
  at: '2026-12-10T12:00:00.000Z', branch: 'cairo', branchLabel: 'القاهرة', network: 'mobile-4g', networkLabel: 'بيانات جوال 4G',
  period: 'noon-peak', periodLabel: 'ذروة الظهر', effectiveType: '4g', count: 30, warmup: 2, timeoutMs: 5000,
  complete: true, results: [{ id: 'gateway', label: 'بوابة النظام', summary }], ...over,
});

test('malformed local history is ignored, never thrown', () => {
  for (const raw of [null, undefined, '', 'not json', '{"a":1}', '42', 'null', '[1,"x",null,{}]']) {
    assert.deepEqual(parseRuns(raw), [], String(raw));
  }
});

test('only valid runs survive mixed history', () => {
  const bad = [
    run({ at: 'yesterday' }),
    run({ results: [] }),
    run({ results: [{ id: 'x', label: 'x', summary: { ...summary, median: 'fast' } }] }),
    run({ results: [{ id: 'x', label: 'x', summary: { ...summary, ok: 31 } }] }),
    run({ complete: 'yes' }),
    run({ branchLabel: 'x'.repeat(500) }),
  ];
  const raw = JSON.stringify([run(), ...bad, run({ at: '2026-12-09T12:00:00.000Z' })]);
  const runs = parseRuns(raw);
  assert.equal(runs.length, 2);
  assert.ok(runs.every(validRun));
});

test('history is capped and newest first', () => {
  let raw = null;
  for (let i = 0; i < MAX_RUNS + 5; i += 1) raw = addRun(raw, run({ at: new Date(Date.UTC(2026, 11, 1, 0, i)).toISOString() }));
  const runs = parseRuns(raw);
  assert.equal(runs.length, MAX_RUNS);
  assert.equal(runs[0].at, new Date(Date.UTC(2026, 11, 1, 0, MAX_RUNS + 4)).toISOString());
  assert.throws(() => addRun(raw, { at: 'x' }), TypeError);
});

test('copied report states what was measured, completeness and field-acceptance status', () => {
  const full = formatReport(run());
  assert.ok(full.includes(MEASUREMENT_NOTE));
  assert.ok(full.includes(FIELD_ACCEPTANCE_NOTE));
  assert.ok(full.includes('مكتمل لكل الأهداف'));
  assert.ok(full.includes('القاهرة') && full.includes('ذروة الظهر'));
  const partial = formatReport(run({ complete: false }));
  assert.ok(partial.includes('جزئي (1 هدفًا فقط'));
});
