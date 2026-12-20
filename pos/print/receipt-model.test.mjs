import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { developmentReceiptModel, exactCents, adenTime, TOTALS, METHODS } from './receipt-model.mjs';
import { validateReceipt, layoutReceipt } from './receipt-render.mjs';

// Run under a device time zone far from Aden: printed times must not depend on it.
process.env.TZ = 'Pacific/Kiritimati';

// Synthetic development receipt shaped like ff360_pos_recent_receipts (schema 1). No real data.
const sample = () => ({
  technical_number: 'DEV-0b7e2a54-6f1c-4d2e-9a3b-5c8d7e6f1a20',
  branch_id: '00000000-0000-4000-8000-000000000001',
  branch_code: 'qa',
  channel: 'delivery',
  issued_at: '2026-12-16T21:30:00+00:00',
  lines: [
    { name: 'سماش برجر دبل', quantity: 2, unit_price: '1250.5', line_total: '2501' },
    { name: 'بطاطس كبيرة', quantity: 1, unit_price: '900', line_total: '900' },
  ],
  items_subtotal: '3401',
  delivery_fee: '300.5',
  total: '3701.5',
  collected: '3500',
  refunded: '200',
  net_collected: '3300',
  uncollected_before_refunds: '201.5',
  methods: { cash: { collected: '3000', refunded: '200' }, wallet: { collected: '500', refunded: '0' }, bank: { collected: '0', refunded: '0' } },
});
const opts = { asOf: '2026-12-16T23:00:00Z', branchName: 'فرع الاختبار' };
const SIZES = { title: 32, body: 24, strong: 26, small: 20 };
const measure = (t, style = 'body') => [...t].length * SIZES[style] * 0.5;

test('maps a consistent development receipt to a valid renderer model', () => {
  const m = developmentReceiptModel(sample(), opts);
  assert.deepEqual(validateReceipt(m).lines.length, 2);
  assert.equal(m.subtitle, 'فاتورة مبيعات — نسخة تطويرية غير تجارية');
  assert.deepEqual(m.meta.map(x => x.label), ['الفرع', 'رقم تقني', 'نوع الطلب', 'تاريخ الإصدار', 'حالة التحصيل حتى', 'العملة']);
  assert.deepEqual(m.meta.slice(0, 5).map(x => x.value), ['فرع الاختبار', sample().technical_number, 'توصيل', '2026-12-17 00:30', '2026-12-17 02:00']);
  assert.deepEqual(m.lines[0], { name: 'سماش برجر دبل', quantity: '2', amount: '2501', notes: ['سعر الوحدة: 1250.5'] });
  for (const paper of [80, 58]) assert.ok(layoutReceipt(m, { paper, measure }).height > 0);
});

test('every printed amount is the database string itself (display only, no arithmetic)', () => {
  const r = sample();
  const m = developmentReceiptModel(r, opts);
  assert.deepEqual(m.totals.slice(0, TOTALS.length).map(x => [x.label, x.value]), TOTALS.map(([k, label]) => [label, r[k]]));
  assert.deepEqual(m.totals.filter(x => x.strong).map(x => x.value), [r.total]);
  assert.deepEqual(m.totals.slice(TOTALS.length).map(x => x.value), METHODS.map(([k]) => r.methods[k].collected + ' / ' + r.methods[k].refunded));
  assert.deepEqual(m.lines.map(x => x.amount), r.lines.map(x => x.line_total));
  assert.ok(m.totals.length <= 12 && m.meta.length <= 12 && m.footer.length <= 6);
});

test('exactCents accepts only exact non-negative two-decimal strings', () => {
  assert.equal(exactCents('0'), 0n);
  assert.equal(exactCents('12.5'), 1250n);
  assert.equal(exactCents('12.05'), 1205n);
  for (const bad of ['', '-1', '01', '1.234', '1e3', ' 1', '1.', 'NaN', 1, null]) assert.equal(exactCents(bad), null, String(bad));
});

test('times are printed in Asia/Aden whatever the device time zone', () => {
  assert.notEqual(new Date(0).getTimezoneOffset(), 0, 'test must run with a non-UTC device time zone');
  assert.equal(adenTime(Date.parse('2026-12-31T21:00:00Z')), '2027-01-01 00:00');
  assert.equal(adenTime(Date.parse('2026-06-01T05:07:00Z')), '2026-06-01 08:07');
});

test('inconsistent or unsafe receipts are refused, so nothing is printed', () => {
  const cases = {
    'line penny mismatch': r => { r.lines[0].unit_price = '1250'; },
    'lines vs subtotal': r => { r.lines[1].unit_price = '901'; r.lines[1].line_total = '901'; },
    'total vs items plus fee': r => { r.total = '3702.5'; r.uncollected_before_refunds = '202.5'; },
    'collection above total': r => { r.collected = '3800'; r.net_collected = '3600'; r.uncollected_before_refunds = '-99'; },
    'refund above collection': r => { r.methods.cash.refunded = '3001'; },
    'net collected disagrees': r => { r.net_collected = '3500'; },
    'uncollected disagrees': r => { r.uncollected_before_refunds = '201'; },
    'method refund above its own collection': r => { r.methods.cash.refunded = '0'; r.methods.bank.refunded = '200'; },
    'methods vs collected': r => { r.methods.bank.collected = '1'; r.methods.bank.refunded = '0'; },
    'methods vs refunded': r => { r.methods.wallet.refunded = '1'; },
    'extra method': r => { r.methods.card = { collected: '0', refunded: '0' }; },
    'missing method': r => { delete r.methods.bank; r.methods.other = { collected: '0', refunded: '0' }; },
    'non-exact amount': r => { r.delivery_fee = '300.500'; },
    'numeric amount': r => { r.delivery_fee = 300; },
    'commercial number': r => { r.technical_number = 'INV-1001'; },
    'unknown channel': r => { r.channel = 'pickup'; },
    'issued after review': r => { r.issued_at = '2026-12-16T23:00:01Z'; },
    'bad timestamp': r => { r.issued_at = 'yesterday'; },
    'zero quantity': r => { r.lines[1].quantity = 0; r.lines[1].line_total = '0'; },
    'fractional quantity': r => { r.lines[1].quantity = 1.5; },
    'string quantity': r => { r.lines[1].quantity = '1'; },
    'no lines': r => { r.lines = []; },
    'control character in name': r => { r.lines[1].name = 'بطاطس\nكبيرة'; },
    'bidi override in name': r => { r.lines[1].name = 'بطاطس \u202ekbr'; },
    'name too long for print': r => { r.lines[1].name = 'ب'.repeat(161); },
  };
  for (const [name, change] of Object.entries(cases)) {
    const r = sample();
    change(r);
    assert.throws(() => developmentReceiptModel(r, opts), TypeError, name);
  }
  assert.throws(() => developmentReceiptModel(sample(), { asOf: opts.asOf }), TypeError, 'branch name required');
  assert.throws(() => developmentReceiptModel(sample(), { ...opts, branchName: 'x\u2066y' }), TypeError, 'unsafe branch name');
  assert.throws(() => developmentReceiptModel(sample(), { ...opts, asOf: undefined }), TypeError, 'asOf required');
});

test('timestamps need an explicit zone and a real calendar time', () => {
  // Zone-less text would be read in the device's time zone (this file runs under Kiritimati).
  for (const bad of ['2026-12-16T12:30:00', '2026-12-16 12:30:00Z', '2026-12-16', '2026-12-16T12:30Z', '2026-02-30T10:00:00Z', '2026-12-16T24:00:00Z',
    '2026-12-16T12:60:00Z', '2026-12-16T12:30:60Z', '2026-12-16T12:30:00+15:00', '2026-12-16T12:30:00+03:60', '2026-12-16T12:30:00.1234567Z', '1999-12-31T23:00:00Z', ' 2026-12-16T12:30:00Z']) {
    const r = sample();
    r.issued_at = bad;
    assert.throws(() => developmentReceiptModel(r, opts), TypeError, 'issued_at ' + bad);
    assert.throws(() => developmentReceiptModel(sample(), { ...opts, asOf: bad }), TypeError, 'asOf ' + bad);
  }
  const at = (issued, asOf = opts.asOf) => developmentReceiptModel({ ...sample(), issued_at: issued }, { ...opts, asOf }).meta.slice(3, 5).map(x => x.value);
  assert.deepEqual(at('2026-12-17T00:30:00+03:00'), ['2026-12-17 00:30', '2026-12-17 02:00']);
  assert.deepEqual(at('2026-12-16T16:30:00-05:00'), ['2026-12-17 00:30', '2026-12-17 02:00']);
  assert.deepEqual(at('2026-12-16T21:30:00.123456+00:00', '2026-12-16T23:00:00.5Z'), ['2026-12-17 00:30', '2026-12-17 02:00']);
  assert.deepEqual(at('2024-02-29T21:30:00Z', '2024-02-29T22:00:00Z'), ['2024-03-01 00:30', '2024-03-01 01:00']);
  assert.throws(() => at('2026-12-16T23:00:00.001Z'), TypeError, 'one millisecond after the review');
  // Ordering keeps all six fraction digits, across equivalent offsets; the printed minute is unchanged.
  assert.deepEqual(at('2026-12-16T23:00:00.000000Z'), ['2026-12-17 02:00', '2026-12-17 02:00']);
  assert.deepEqual(at('2026-12-17T02:00:00.000000+03:00'), ['2026-12-17 02:00', '2026-12-17 02:00']);
  assert.deepEqual(at('2026-12-16T23:00:00.000001Z', '2026-12-17T02:00:00.000001+03:00'), ['2026-12-17 02:00', '2026-12-17 02:00']);
  assert.deepEqual(at('2026-12-16T23:00:00.000999Z', '2026-12-16T12:00:00.000999-11:00'), ['2026-12-17 02:00', '2026-12-17 02:00']);
  assert.deepEqual(at('2026-12-16T23:00:00.000999Z', '2026-12-16T23:00:00.001Z'), ['2026-12-17 02:00', '2026-12-17 02:00']);
  for (const [issued, asOf] of [['2026-12-16T23:00:00.000001Z', opts.asOf], ['2026-12-17T02:00:00.000001+03:00', opts.asOf],
    ['2026-12-16T23:00:00.000002Z', '2026-12-17T02:00:00.000001+03:00'], ['2026-12-16T23:00:00.000999Z', '2026-12-16T23:00:00.000998Z']]) {
    assert.throws(() => at(issued, asOf), TypeError, 'one microsecond after the review: ' + issued + ' / ' + asOf);
  }
  // Exact beyond 2^53 microseconds (from 2255) up to the last accepted instant.
  for (const [issued, asOf] of [['2256-12-16T20:00:00.000001Z', '2256-12-16T20:00:00Z'],
    ['9999-12-31T23:59:59.999999Z', '9999-12-31T23:59:59.999998Z'], ['9999-12-31T20:59:59.999999-03:00', '9999-12-31T23:59:59.999998Z']]) {
    assert.throws(() => at(issued, asOf), TypeError, 'one microsecond after the review, far future: ' + issued + ' / ' + asOf);
  }
  assert.doesNotThrow(() => at('2256-12-16T20:00:00.000001Z', '2256-12-16T20:00:00.000001Z'));
  assert.doesNotThrow(() => at('9999-12-31T23:59:59.999998Z', '9999-12-31T23:59:59.999999Z'));
});

test('the adapter is display only: no network, storage, DOM or clock access', () => {
  const src = readFileSync(new URL('./receipt-model.mjs', import.meta.url), 'utf8');
  for (const token of ['fetch(', 'XMLHttpRequest', 'localStorage', 'sessionStorage', 'indexedDB', 'document.', 'window.', 'Date.now', 'new Date()', 'toLocale', 'Math.round', 'toFixed', 'parseFloat', 'Number(']) {
    assert.ok(!src.includes(token), 'unexpected ' + token);
  }
});
