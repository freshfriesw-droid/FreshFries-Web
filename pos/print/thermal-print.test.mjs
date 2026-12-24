import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { developmentReceiptJob, printerTestJob, sheetJob, thermalPrinter, THERMAL_PAPER, THERMAL_CUT, THERMAL_FEED_LINES } from './thermal-print.mjs';
import { GRAY_STEPS, LONG_ROWS, PATTERN_HEIGHT, TEST_TITLE, patternRects, printerTestModel, rampInk } from './printer-test.mjs';
import { sheetModel } from './sheet-model.mjs';
import { decodeRasterJob } from './escpos-raster.mjs';
import { bundle, build, SOURCES } from './build-runtime.mjs';

// Minimal 2D canvas for Node: text has a width, rules burn black rows. Real glyphs are checked in Chrome.
function createCanvas(w, h) {
  const rects = [];
  const ctx = {
    font: '24px sans-serif', fillStyle: '#000', save() {}, restore() {},
    measureText(t) { return { width: [...t].length * (parseInt(this.font.match(/(\d+)px/)?.[1] || '24', 10) / 2) }; },
    fillRect(x, y, rw, rh) { if (this.fillStyle === '#000') rects.push([x, y, rw, rh]); },
    fillText() {},
    getImageData(x0, y0, iw, ih) {
      const data = new Uint8ClampedArray(iw * ih * 4).fill(255);
      for (const [x, y, rw, rh] of rects) {
        for (let yy = Math.max(0, Math.floor(y)); yy < Math.min(ih, Math.ceil(y + rh)); yy++) {
          for (let xx = Math.max(0, Math.floor(x)); xx < Math.min(iw, Math.ceil(x + rw)); xx++) data.fill(0, (yy * iw + xx) * 4, (yy * iw + xx) * 4 + 3);
        }
      }
      return { width: iw, height: ih, data };
    },
  };
  return { width: w, height: h, getContext: () => ctx };
}

// Synthetic development receipt shaped like ff360_pos_recent_receipts (schema 1). No real data.
const sample = () => ({
  technical_number: 'DEV-0b7e2a54-6f1c-4d2e-9a3b-5c8d7e6f1a20', branch_id: 'qa', branch_code: 'qa', channel: 'local',
  issued_at: '2026-12-16T21:30:00Z',
  lines: [{ name: 'سماش برجر دبل', quantity: 2, unit_price: '1250.5', line_total: '2501' }, { name: 'بطاطس كبيرة', quantity: 1, unit_price: '900', line_total: '900' }],
  items_subtotal: '3401', delivery_fee: '0', total: '3401', collected: '3401', refunded: '0', net_collected: '3401', uncollected_before_refunds: '0',
  methods: { cash: { collected: '3401', refunded: '0' }, wallet: { collected: '0', refunded: '0' }, bank: { collected: '0', refunded: '0' } },
});
const opts = { asOf: '2026-12-16T23:00:00Z', branchName: 'فرع الاختبار', createCanvas };
const ADDR = '00:11:22:AA:BB:CC';

function fakeScope(answer) {
  const listeners = [], sent = [];
  return {
    sent,
    FF360NativePrinter: {
      postMessage(text) {
        const m = JSON.parse(text);
        sent.push(m);
        const reply = answer(m);
        if (reply !== undefined) queueMicrotask(() => listeners.forEach(l => l({ data: JSON.stringify(reply) })));
      },
      addEventListener(type, l) { if (type === 'message') listeners.push(l); },
    },
  };
}

test('the RPP300 job is 80 mm, fed, uncut and decodes exactly', () => {
  assert.equal(THERMAL_PAPER, 80);
  assert.equal(THERMAL_CUT, false);
  const job = developmentReceiptJob(sample(), opts);
  const back = decodeRasterJob(job);
  assert.equal(back.dots, 576);
  assert.equal(back.cut, false);
  assert.equal(back.feedLines, 4); // clears the tear bar
  assert.equal(THERMAL_FEED_LINES, 4);
  assert.ok(back.height > 200 && back.height < 3000, String(back.height));
  assert.ok(back.bits.some(b => b === 1), 'rules are printed');
  const small = decodeRasterJob(developmentReceiptJob(sample(), { ...opts, paper: 58 }));
  assert.equal(small.dots, 384);
  for (const paper of [76, '80', 80.5]) assert.throws(() => developmentReceiptJob(sample(), { ...opts, paper }), TypeError);
});

test('outside the Android shell there is no printer', () => {
  assert.equal(thermalPrinter({ scope: {} }), null);
  assert.equal(thermalPrinter({ scope: { FF360NativePrinter: { postMessage() {} } } }), null);
});

test('lists paired printers and sends exactly the built job', async () => {
  const scope = fakeScope(m => m.op === 'list'
    ? { v: 1, id: m.id, ok: true, printers: [{ name: 'RPP300', address: ADDR }] }
    : { v: 1, id: m.id, ok: true, printed: Buffer.from(m.job, 'base64').length });
  const printer = thermalPrinter({ scope });
  assert.deepEqual(await printer.list(), [{ name: 'RPP300', address: ADDR }]);
  const expected = developmentReceiptJob(sample(), opts);
  assert.equal(await printer.printDevelopmentReceipt(ADDR, sample(), opts), expected.length);
  assert.equal(scope.sent.length, 2);
  assert.equal(scope.sent[1].op, 'print');
  assert.equal(scope.sent[1].address, ADDR);
  assert.deepEqual(new Uint8Array(Buffer.from(scope.sent[1].job, 'base64')), expected);
});

test('an invalid receipt or address never reaches the bridge', async () => {
  const scope = fakeScope(m => ({ v: 1, id: m.id, ok: true, printed: 0 }));
  const printer = thermalPrinter({ scope, timeoutMs: 20 });
  const bad = [
    r => { r.lines[0].line_total = '2501.5'; },
    r => { r.methods.cash.refunded = '1'; },
    r => { r.technical_number = 'INV-1'; },
    r => { r.lines[0].name = 'x\u202Ey'; },
  ];
  for (const change of bad) {
    const r = sample();
    change(r);
    await assert.rejects(printer.printDevelopmentReceipt(ADDR, r, opts), TypeError);
  }
  await assert.rejects(printer.printDevelopmentReceipt(ADDR, sample(), { ...opts, branchName: '' }), TypeError);
  await assert.rejects(printer.printDevelopmentReceipt('00:11:22:aa:bb:cc', sample(), opts), TypeError);
  assert.equal(scope.sent.length, 0);
});

const AT = Date.UTC(2026, 11, 24, 1, 5);

test('the test page says it is not an invoice and carries no number, order or payment', () => {
  for (const kind of ['short', 'long']) {
    const m = printerTestModel(kind, { at: AT });
    assert.equal(m.title, 'اختبار — ليس فاتورة');
    assert.equal(m.footer[0], TEST_TITLE);
    assert.equal(m.meta[0].value, '2026-12-24 04:05'); // Asia/Aden whatever the device zone
    assert.doesNotMatch(JSON.stringify(m), /DEV-|INV|رقم الفاتورة|الفرع/);
  }
  assert.equal(printerTestModel('long', { at: AT }).lines.length, LONG_ROWS);
  assert.equal(printerTestModel('long', { at: AT }).lines.at(-1).amount, LONG_ROWS + ' / ' + LONG_ROWS);
  for (const kind of ['x', undefined, 'toString']) assert.throws(() => printerTestModel(kind, { at: AT }), TypeError);
  for (const at of [undefined, NaN, -1, '1', 8.64e15]) assert.throws(() => printerTestModel('short', { at }), TypeError);
});

test('the test job has an unbroken frame, thin lines and a full gray ramp in the printed dots', () => {
  for (const [paper, dots] of [[80, 576], [58, 384]]) {
    const heights = {};
    for (const kind of ['short', 'long']) {
      const job = decodeRasterJob(printerTestJob(kind, { at: AT, paper, createCanvas }));
      const { bits, height } = job, at = (x, y) => bits[y * dots + x];
      assert.equal(job.dots, dots);
      assert.equal(job.cut, false);
      assert.equal(job.feedLines, THERMAL_FEED_LINES);
      heights[kind] = height;
      for (let y = 0; y < height; y++) assert.ok(at(0, y) && at(1, y) && at(dots - 1, y) && at(dots - 2, y), 'side frame at row ' + y);
      for (let x = 0; x < dots; x++) assert.ok(at(x, 0) && at(x, 1) && at(x, height - 1) && at(x, height - 2), 'end frame at dot ' + x);
      const top = height - PATTERN_HEIGHT;
      // A 1-dot horizontal line prints exactly one row; a 1-dot vertical one exactly one column.
      assert.deepEqual([35, 36, 37].map(y => at(100, top + y)), [0, 1, 0]);
      assert.deepEqual([15, 16, 17, 18].map(x => at(x, top + 100)), [0, 1, 0, 1]);
      const span = dots - 32, ink = Array(GRAY_STEPS).fill(0), all = Array(GRAY_STEPS).fill(0);
      for (let y = 152; y < 232; y++) for (let x = 16; x < dots - 16; x++) { const s = Math.floor((x - 16) * GRAY_STEPS / span); all[s]++; ink[s] += at(x, top + y); }
      ink.forEach((v, i) => assert.ok(Math.abs(v / all[i] - i / (GRAY_STEPS - 1)) < 0.03, 'gray step ' + i + ': ' + v / all[i]));
    }
    assert.ok(heights.short < 1200, 'short ' + heights.short);
    assert.ok(heights.long > 2500 && heights.long < 4000, 'long ' + heights.long);
  }
  assert.ok(patternRects(576).every(([x, y, w, h]) => x >= 16 && x + w <= 560 && y >= 0 && y + h <= 152));
  assert.equal(rampInk(15, 0, 576), false);
  assert.equal(rampInk(560, 0, 576), false);
});

test('printTest sends only the test page to the chosen address, and nothing when invalid', async () => {
  const scope = fakeScope(m => ({ v: 1, id: m.id, ok: true, printed: Buffer.from(m.job, 'base64').length }));
  const printer = thermalPrinter({ scope });
  const expected = printerTestJob('short', { at: AT, createCanvas });
  await assert.rejects(printer.printTest(ADDR, 'invoice', { at: AT, createCanvas }), TypeError);
  await assert.rejects(printer.printTest('', 'short', { at: AT, createCanvas }), TypeError);
  assert.equal(scope.sent.length, 0);
  assert.equal(await printer.printTest(ADDR, 'short', { at: AT, createCanvas }), expected.length);
  assert.equal(scope.sent.length, 1);
  assert.deepEqual(Object.keys(scope.sent[0]).sort(), ['address', 'id', 'job', 'op', 'v']);
  assert.deepEqual(new Uint8Array(Buffer.from(scope.sent[0].job, 'base64')), expected);
  for (const paper of [76, '80']) assert.throws(() => printerTestJob('short', { at: AT, paper, createCanvas }), TypeError);
});

const sheet = () => ({
  title: 'QA-1', paper: 58, heading: 'فاتورة تطويرية — ليست فاتورة رسمية',
  before: [['', 'DEV-0b7e2a54-6f1c-4d2e-9a3b-5c8d7e6f1a20'], ['الفرع', 'فرع الاختبار']],
  lines: [{ name: 'سماش برجر دبل', quantity: 2, unit_price: '1250.50', line_total: '2501.00', notes: 'بدون بصل\nصوص جانبي' }],
  after: [['الإجمالي', '2501.00 ر.ي'], ['المتبقي', '0.00 ر.ي']], foot: 'نص أخير',
});

test('a cashier sheet keeps every value, note and paper width', () => {
  const m = sheetModel(sheet());
  assert.equal(m.title, 'فريش فرايز | Fresh Fries');
  assert.equal(m.subtitle, 'فاتورة تطويرية — ليست فاتورة رسمية');
  assert.deepEqual(m.meta, [{ label: 'الرقم', value: 'DEV-0b7e2a54-6f1c-4d2e-9a3b-5c8d7e6f1a20' }, { label: 'الفرع', value: 'فرع الاختبار' }]);
  assert.deepEqual(m.lines, [{ name: 'سماش برجر دبل', quantity: '2', amount: '2501.00', notes: ['سعر الوحدة: 1250.50', 'بدون بصل صوص جانبي'] }]);
  assert.deepEqual(m.totals, [{ label: 'الإجمالي', value: '2501.00 ر.ي', strong: true }, { label: 'المتبقي', value: '0.00 ر.ي' }]);
  assert.deepEqual(m.footer, ['نص أخير']);
  const long = sheet();
  long.lines[0].notes = 'ملاحظة '.repeat(100);
  assert.equal(sheetModel(long).lines[0].notes.slice(1).join(' ').replace(/ +/g, ' ').trim(), long.lines[0].notes.trim());
  // A slip without prices (order preparation) has no unit price and no amount.
  const slip = sheet();
  slip.lines = [{ name: 'فرايز', quantity: 3 }];
  slip.after = [];
  assert.deepEqual(sheetModel(slip).lines, [{ name: 'فرايز', quantity: '3', amount: '—', notes: [] }]);
  // A shift report or a voucher has no lines; every closing line is kept, long ones split.
  const report = { ...sheet(), lines: [], foot: ['السبب: ' + 'سبب '.repeat(120).trim(), 'توقيع المستلم: ....'] };
  assert.deepEqual(sheetModel(report).lines, []);
  assert.equal(sheetModel(report).footer.join(' '), report.foot.join(' '));
  assert.ok(sheetModel(report).footer.length > 2);
  assert.equal(decodeRasterJob(sheetJob(report, { createCanvas })).dots, 384);
  for (const paper of [58, 80]) assert.equal(decodeRasterJob(sheetJob({ ...sheet(), paper }, { createCanvas })).dots, paper === 58 ? 384 : 576);
});

test('a sheet that cannot be printed whole is refused before the bridge', async () => {
  const scope = fakeScope(m => ({ v: 1, id: m.id, ok: true, printed: Buffer.from(m.job, 'base64').length }));
  const printer = thermalPrinter({ scope });
  const bad = [
    s => { s.paper = 76; },
    s => { s.heading = ''; },
    s => { s.lines = []; s.after = []; },
    s => { s.foot = ['كلمة '.repeat(600)]; },
    s => { s.foot = [7]; },
    s => { s.lines[0].name = 'x\u202Ey'; },
    s => { s.lines[0].notes = 'x\u202Ey'; },
    s => { s.lines[0].notes = 'كلمة '.repeat(400); },
    s => { s.lines[0].line_total = undefined; },
    s => { s.lines[0].unit_price = undefined; },
    s => { s.lines[0].quantity = 1.5; },
    s => { s.before = Array.from({ length: 13 }, () => ['أ', 'ب']); },
    s => { s.after = [['الإجمالي', '']]; },
  ];
  for (const [i, change] of bad.entries()) {
    const s = sheet();
    change(s);
    await assert.rejects(printer.printSheet(ADDR, s, { createCanvas }), TypeError, 'case ' + i);
  }
  assert.throws(() => sheetModel({ ...sheet(), lines: [], after: [] }), /nothing to print/);
  assert.equal(scope.sent.length, 0);
  const expected = sheetJob(sheet(), { createCanvas });
  assert.equal(await printer.printSheet(ADDR, sheet(), { createCanvas }), expected.length);
  assert.deepEqual(new Uint8Array(Buffer.from(scope.sent[0].job, 'base64')), expected);
});

test('printer errors keep their code for the page', async () => {
  const scope = fakeScope(m => ({ v: 1, id: m.id, ok: false, error: 'bluetooth_off' }));
  await assert.rejects(thermalPrinter({ scope }).printDevelopmentReceipt(ADDR, sample(), opts), e => e.code === 'bluetooth_off');
});

test('the published bundle is the exact build of these sources and behaves the same', async () => {
  assert.equal(readFileSync(new URL('../../scripts/ff360-thermal-print.mjs', import.meta.url), 'utf8'), build());
  const published = await import('../../scripts/ff360-thermal-print.mjs');
  assert.deepEqual(Object.keys(published).sort(), ['THERMAL_PAPER', 'developmentReceiptJob', 'printerTestJob', 'sheetJob', 'thermalPrinter']);
  assert.deepEqual(published.developmentReceiptJob(sample(), opts), developmentReceiptJob(sample(), opts));
  assert.equal(published.thermalPrinter({ scope: {} }), null);
});

test('the bundler rejects module syntax it does not understand', () => {
  const ok = Object.fromEntries(SOURCES.map(f => [f, readFileSync(new URL(f, import.meta.url), 'utf8')]));
  const variants = [
    ['escpos-raster.mjs', s => s + 'export default 1;\n'],
    ['escpos-raster.mjs', s => s + 'export { PAPER_DOTS as X };\n'],
    ['receipt-render.mjs', s => s.replace("from './escpos-raster.mjs'", "from './missing.mjs'")],
    ['receipt-render.mjs', s => s.replace('{ PAPER_DOTS }', '{ NOT_EXPORTED }')],
    ['native-printer.mjs', s => s + 'const late = import("./x.mjs");\n'],
    ['thermal-print.mjs', s => s.replace('export function thermalPrinter', 'function thermalPrinter')],
    ['escpos-raster.mjs', s => s.replace(/\n$/, '')],
  ];
  assert.ok(bundle(f => ok[f]).length > 0);
  for (const [file, change] of variants) assert.throws(() => bundle(f => (f === file ? change(ok[f]) : ok[f])), Error, file);
});
