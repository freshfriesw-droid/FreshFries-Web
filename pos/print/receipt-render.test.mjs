import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { validateReceipt, wrap, layoutReceipt, drawLayout, fontOf, LIMITS, MAX_HEIGHT } from './receipt-render.mjs';
import { buildReceiptJob, PAPER_DOTS } from './escpos-raster.mjs';

// Deterministic stand-in for ctx.measureText: width grows with length and font size.
const SIZES = { title: 32, body: 24, strong: 26, small: 20 };
const measure = (t, style = 'body') => [...t].length * SIZES[style] * 0.5;

const sample = () => ({
  title: 'فريش فرايز',
  subtitle: 'فرع حدة — نسخة اختبار',
  meta: [{ label: 'رقم الطلب', value: 'QA-0001' }, { label: 'الوقت', value: '2026-12-16 21:30' }],
  lines: [
    { name: 'سماش برجر دبل مع جبن إضافي وصوص خاص', quantity: '2', amount: '4,000', notes: ['بدون بصل', 'صوص جانبي'] },
    { name: 'بطاطس كبيرة', quantity: '1', amount: '900' },
  ],
  totals: [{ label: 'الإجمالي', value: '4,900', strong: true }, { label: 'المدفوع نقدًا', value: '5,000' }],
  footer: ['شكرًا لزيارتكم'],
});

test('validateReceipt accepts the documented shape and returns a normalized copy', () => {
  const r = sample();
  const v = validateReceipt(r);
  assert.equal(v.lines.length, 2);
  assert.deepEqual(v.lines[1].notes, []);
  assert.equal(v.totals[1].strong, false);
  assert.notEqual(v, r);
});

test('validateReceipt rejects anything outside the contract', () => {
  const bad = [
    r => { r.extra = 1; },
    r => { delete r.title; },
    r => { r.lines = []; r.totals = []; },
    r => { r.lines[0].amount = 4000; },
    r => { r.lines[0].price = '1'; },
    r => { r.title = ''; },
    r => { r.title = 'x'.repeat(LIMITS.text + 1); },
    r => { r.footer = ['سطر\nجديد']; },
    r => { r.lines[0].name = 'abc\u202Edef'; },
    r => { r.lines[0].name = 'abc\u2067def'; },
    r => { r.totals[0].strong = 'yes'; },
    r => { r.lines[0].notes = Array(LIMITS.notes + 1).fill('n'); },
    r => { r.lines = Array(LIMITS.lines + 1).fill(sample().lines[1]); },
    r => { r.meta = {}; },
    r => { r.meta[0] = null; },
  ];
  for (const [i, mutate] of bad.entries()) {
    const r = sample();
    mutate(r);
    assert.throws(() => validateReceipt(r), TypeError, 'case ' + i);
  }
});

test('wrap never exceeds the width and keeps every character', () => {
  for (const width of [40, 100, 250]) {
    for (const s of ['قصير', 'كلمة طويلة جدًا جدًا في سطر واحد', 'x'.repeat(60), 'a bb ccc dddd eeeee']) {
      const lines = wrap(s, width, t => measure(t));
      for (const l of lines) assert.ok(measure(l) <= width, l);
      assert.equal(lines.join('').replace(/ /g, ''), s.replace(/ /g, ''));
    }
  }
});

for (const paper of [80, 58]) {
  test('layout for ' + paper + ' mm keeps all ink inside the margins and rows in order', () => {
    const { width, height, ops } = layoutReceipt(sample(), { paper, measure });
    assert.equal(width, PAPER_DOTS[paper]);
    let lastY = 0;
    for (const op of ops) {
      assert.ok(op.y >= lastY, 'rows go down');
      lastY = op.y;
      if (op.type === 'rule') { assert.ok(op.x0 >= 8 && op.x1 <= width - 8); continue; }
      const w = measure(op.text, op.style);
      const [a, b] = op.align === 'right' ? [op.x - w, op.x] : op.align === 'left' ? [op.x, op.x + w] : [op.x - w / 2, op.x + w / 2];
      assert.ok(a >= 8 - 1e-9 && b <= width - 8 + 1e-9, 'inside margins: ' + op.text);
    }
    assert.ok(height > lastY && height <= MAX_HEIGHT);
    // Label (right) and value (left) on the same row never overlap.
    const rows = new Map();
    for (const op of ops.filter(o => o.type === 'text')) rows.set(op.y, [...(rows.get(op.y) || []), op]);
    for (const row of rows.values()) {
      const r = row.find(o => o.align === 'right'), l = row.find(o => o.align === 'left');
      if (r && l) assert.ok(l.x + measure(l.text, l.style) + 12 <= r.x - measure(r.text, r.style) + 1e-9, 'gap between label and value');
    }
    // Every input string appears in the drawing.
    const drawn = ops.filter(o => o.type === 'text').map(o => o.text).join(' ');
    for (const s of ['4,000', '900', '4,900', '5,000', 'QA-0001', 'بدون بصل', 'شكرًا لزيارتكم']) assert.ok(drawn.includes(s), s);
  });
}

test('layout refuses a receipt taller than the encoder limit, and the limits agree', () => {
  const r = sample();
  r.lines = Array(LIMITS.lines).fill({ name: 'صنف', quantity: '1', amount: '1', notes: Array(LIMITS.notes).fill('ملاحظة') });
  assert.throws(() => layoutReceipt(r, { measure }), /taller than 20000/);
  const image = h => ({ width: 1, height: h, data: new Uint8ClampedArray(h * 4).fill(255) });
  assert.doesNotThrow(() => buildReceiptJob(image(MAX_HEIGHT), { paper: 80 }));
  assert.throws(() => buildReceiptJob(image(MAX_HEIGHT + 1), { paper: 80 }));
});

test('layout checks paper and measure', () => {
  assert.throws(() => layoutReceipt(sample(), { paper: 57, measure }), TypeError);
  assert.throws(() => layoutReceipt(sample(), { paper: 80 }), TypeError);
});

test('drawLayout paints white paper first, then exactly the planned ink, RTL text with LTR values', () => {
  const layout = layoutReceipt(sample(), { measure });
  const calls = [];
  const ctx = new Proxy({}, {
    get: (_, k) => (k === 'save' || k === 'restore') ? () => {} : (...a) => calls.push([k, ...a, { ...state }]),
    set: (_, k, v) => { state[k] = v; return true; },
  });
  const state = {};
  drawLayout(ctx, layout);
  assert.deepEqual(calls[0].slice(0, 5), ['fillRect', 0, 0, layout.width, layout.height]);
  assert.equal(calls[0][5].fillStyle, '#fff');
  const texts = calls.filter(c => c[0] === 'fillText');
  assert.equal(texts.length, layout.ops.filter(o => o.type === 'text').length);
  for (const c of texts) {
    const s = c[4];
    assert.equal(s.fillStyle, '#000');
    // Values on the left keep left-to-right order (a time must not flip); everything else is RTL.
    assert.equal(s.direction, s.textAlign === 'left' ? 'ltr' : 'rtl', c[1]);
    assert.ok(s.font === fontOf('title') || s.font === fontOf('body') || s.font === fontOf('strong') || s.font === fontOf('small'));
  }
  assert.equal(calls.filter(c => c[0] === 'fillRect').length, 1 + layout.ops.filter(o => o.type === 'rule').length);
});

test('module stays display-only: no network, storage, DOM or money arithmetic', () => {
  const src = readFileSync(new URL('./receipt-render.mjs', import.meta.url), 'utf8').replace(/\/\/.*$/gm, '');
  for (const token of ['fetch(', 'XMLHttpRequest', 'localStorage', 'indexedDB', 'document.', 'window.', 'parseFloat', 'Number(', 'toFixed', 'import(']) {
    assert.ok(!src.includes(token), token);
  }
});
