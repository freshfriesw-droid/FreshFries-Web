// D3: lay out and draw a receipt as an image for the ESC/POS raster encoder.
// Display only: every value arrives as a ready-made string. Nothing here computes,
// rounds or totals money, assigns numbers, or touches DOM, network or storage
// beyond the canvas it is given.
import { PAPER_DOTS } from './escpos-raster.mjs';

export const MAX_HEIGHT = 20000; // same limit as the encoder (checked by the tests)

export const LIMITS = Object.freeze({ text: 160, meta: 12, lines: 200, notes: 6, totals: 12, footer: 16 });
const MARGIN = 8;
const FONT_FAMILY = '"Noto Naskh Arabic","Noto Sans Arabic","DejaVu Sans",Arial,sans-serif';
const STYLES = Object.freeze({
  title: { size: 32, weight: 'bold' },
  body: { size: 24, weight: 'normal' },
  strong: { size: 26, weight: 'bold' },
  small: { size: 20, weight: 'normal' },
});
const GAP = 6;

function fail(message) {
  throw new TypeError('receipt: ' + message);
}

export function fontOf(style) {
  const s = STYLES[style];
  return s.weight + ' ' + s.size + 'px ' + FONT_FAMILY;
}

function lineHeight(style) {
  return Math.ceil(STYLES[style].size * 1.35);
}

function text(value, where, optional = false) {
  if (optional && value === undefined) return undefined;
  if (typeof value !== 'string') fail(where + ' must be a string');
  if (value.length < 1 || value.length > LIMITS.text) fail(where + ' must be 1..' + LIMITS.text + ' characters');
  // Control and bidi-override characters could reorder or hide printed text.
  if (/[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/.test(value)) fail(where + ' has a control or direction-override character');
  return value;
}

function list(value, max, where, optional = false) {
  if (optional && value === undefined) return [];
  if (!Array.isArray(value)) fail(where + ' must be an array');
  if (value.length > max) fail(where + ' allows at most ' + max + ' entries');
  return value;
}

function exactKeys(obj, required, optional, where) {
  if (obj === null || typeof obj !== 'object' || Array.isArray(obj)) fail(where + ' must be an object');
  const keys = Object.keys(obj);
  for (const k of required) if (!keys.includes(k)) fail(where + ' is missing ' + k);
  for (const k of keys) if (!required.includes(k) && !optional.includes(k)) fail(where + ' has unknown field ' + k);
}

/** Validate a receipt model and return a normalized copy. Throws TypeError on any deviation. */
export function validateReceipt(receipt) {
  exactKeys(receipt, ['title', 'lines', 'totals'], ['subtitle', 'meta', 'footer'], 'receipt');
  const out = {
    title: text(receipt.title, 'title'),
    subtitle: text(receipt.subtitle, 'subtitle', true),
    meta: list(receipt.meta, LIMITS.meta, 'meta', true).map((m, i) => {
      exactKeys(m, ['label', 'value'], [], 'meta[' + i + ']');
      return { label: text(m.label, 'meta[' + i + '].label'), value: text(m.value, 'meta[' + i + '].value') };
    }),
    lines: list(receipt.lines, LIMITS.lines, 'lines').map((l, i) => {
      exactKeys(l, ['name', 'quantity', 'amount'], ['notes'], 'lines[' + i + ']');
      return {
        name: text(l.name, 'lines[' + i + '].name'),
        quantity: text(l.quantity, 'lines[' + i + '].quantity'),
        amount: text(l.amount, 'lines[' + i + '].amount'),
        notes: list(l.notes, LIMITS.notes, 'lines[' + i + '].notes', true).map((n, j) => text(n, 'lines[' + i + '].notes[' + j + ']')),
      };
    }),
    totals: list(receipt.totals, LIMITS.totals, 'totals').map((t, i) => {
      exactKeys(t, ['label', 'value'], ['strong'], 'totals[' + i + ']');
      if (t.strong !== undefined && typeof t.strong !== 'boolean') fail('totals[' + i + '].strong must be a boolean');
      return { label: text(t.label, 'totals[' + i + '].label'), value: text(t.value, 'totals[' + i + '].value'), strong: t.strong === true };
    }),
    footer: list(receipt.footer, LIMITS.footer, 'footer', true).map((f, i) => text(f, 'footer[' + i + ']')),
  };
  // A slip may have no amounts and a shift report no item lines, but never neither.
  if (out.lines.length < 1 && out.totals.length < 1) fail('must have lines or totals');
  return out;
}

/** Greedy word wrap; a single word wider than the width is split by characters. */
export function wrap(value, width, measure) {
  if (!(width > 0)) fail('wrap width must be positive');
  const out = [];
  let line = '';
  const push = word => {
    if (measure(word) <= width) return word;
    let part = '';
    for (const ch of word) {
      if (part && measure(part + ch) > width) { out.push(part); part = ch; } else part += ch;
    }
    return part;
  };
  for (const word of value.split(/ +/).filter(Boolean)) {
    const candidate = line ? line + ' ' + word : word;
    if (measure(candidate) <= width) { line = candidate; continue; }
    if (line) out.push(line);
    line = push(word);
  }
  if (line) out.push(line);
  return out;
}

/**
 * Lay out a validated receipt as drawing operations. `measure(text, style)` returns the
 * advance width in dots (the browser passes ctx.measureText). Returns {width, height, ops}.
 */
export function layoutReceipt(receipt, { paper = 80, measure } = {}) {
  const width = PAPER_DOTS[paper];
  if (!width) fail('paper must be 80 or 58');
  if (typeof measure !== 'function') fail('measure must be a function');
  const r = validateReceipt(receipt);
  const right = width - MARGIN, left = MARGIN, inner = width - 2 * MARGIN;
  const ops = [];
  let y = MARGIN;
  const row = (style, parts) => {
    const h = lineHeight(style);
    const baseline = y + Math.round(STYLES[style].size * 1.05);
    for (const p of parts) ops.push({ type: 'text', style, text: p.text, x: p.x, y: baseline, align: p.align, dir: p.dir || 'rtl' });
    y += h;
  };
  const centred = (style, value) => {
    for (const l of wrap(value, inner, t => measure(t, style))) row(style, [{ text: l, x: Math.round(width / 2), align: 'center' }]);
  };
  const rule = () => { y += GAP; ops.push({ type: 'rule', x0: left, x1: right, y, thickness: 2 }); y += 2 + GAP; };
  // Label on the right (RTL start), value on the left; a long label wraps beside the value.
  const pair = (style, label, value) => {
    const valueWidth = Math.min(Math.ceil(measure(value, style)), Math.floor(inner / 2));
    const labelWidth = inner - valueWidth - 12;
    const labels = wrap(label, labelWidth, t => measure(t, style));
    const values = wrap(value, Math.floor(inner / 2), t => measure(t, style));
    for (let i = 0; i < Math.max(labels.length, values.length); i++) {
      const parts = [];
      if (labels[i]) parts.push({ text: labels[i], x: right, align: 'right' });
      // Values (amounts, codes, times) keep their own left-to-right order.
      if (values[i]) parts.push({ text: values[i], x: left, align: 'left', dir: 'ltr' });
      row(style, parts);
    }
  };

  centred('title', r.title);
  if (r.subtitle) centred('small', r.subtitle);
  if (r.meta.length) { rule(); for (const m of r.meta) pair('small', m.label, m.value); }
  if (r.lines.length) rule();
  for (const l of r.lines) {
    pair('body', l.quantity + ' × ' + l.name, l.amount);
    for (const n of l.notes) for (const w of wrap('• ' + n, inner - 24, t => measure(t, 'small'))) row('small', [{ text: w, x: right - 24, align: 'right' }]);
  }
  if (r.totals.length) rule();
  for (const t of r.totals) pair(t.strong ? 'strong' : 'body', t.label, t.value);
  if (r.footer.length) { rule(); for (const f of r.footer) centred('small', f); }
  const height = y + MARGIN;
  if (height > MAX_HEIGHT) fail('receipt is taller than ' + MAX_HEIGHT + ' rows');
  return { width, height, ops };
}

/** Draw the layout on a 2D context sized width × height: white paper, black ink. */
export function drawLayout(ctx, layout) {
  ctx.save();
  ctx.fillStyle = '#fff';
  ctx.fillRect(0, 0, layout.width, layout.height);
  ctx.fillStyle = '#000';
  ctx.textBaseline = 'alphabetic';
  for (const op of layout.ops) {
    if (op.type === 'rule') { ctx.fillRect(op.x0, op.y, op.x1 - op.x0, op.thickness); continue; }
    ctx.font = fontOf(op.style);
    ctx.direction = op.dir;
    ctx.textAlign = op.align;
    ctx.fillText(op.text, op.x, op.y);
  }
  ctx.restore();
}

/**
 * Render a receipt to ImageData. `createCanvas(w, h)` must return a canvas with getContext('2d');
 * by default an OffscreenCanvas is used (browser or worker).
 */
export function renderReceiptImage(receipt, { paper = 80, createCanvas } = {}) {
  const make = createCanvas || ((w, h) => {
    if (typeof OffscreenCanvas !== 'function') fail('no canvas available; pass createCanvas');
    return new OffscreenCanvas(w, h);
  });
  const probe = make(1, 1).getContext('2d');
  const measure = (t, style) => { probe.font = fontOf(style); return probe.measureText(t).width; };
  const layout = layoutReceipt(receipt, { paper, measure });
  const ctx = make(layout.width, layout.height).getContext('2d');
  drawLayout(ctx, layout);
  return ctx.getImageData(0, 0, layout.width, layout.height);
}
