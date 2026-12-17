import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { developmentReceiptJob, thermalPrinter, THERMAL_PAPER, THERMAL_CUT, THERMAL_FEED_LINES } from './thermal-print.mjs';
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

test('printer errors keep their code for the page', async () => {
  const scope = fakeScope(m => ({ v: 1, id: m.id, ok: false, error: 'bluetooth_off' }));
  await assert.rejects(thermalPrinter({ scope }).printDevelopmentReceipt(ADDR, sample(), opts), e => e.code === 'bluetooth_off');
});

test('the published bundle is the exact build of these sources and behaves the same', async () => {
  assert.equal(readFileSync(new URL('../../scripts/ff360-thermal-print.mjs', import.meta.url), 'utf8'), build());
  const published = await import('../../scripts/ff360-thermal-print.mjs');
  assert.deepEqual(Object.keys(published).sort(), ['THERMAL_PAPER', 'developmentReceiptJob', 'thermalPrinter']);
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
