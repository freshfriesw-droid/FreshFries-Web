// D3: printed test pages for the branch receipt printer. Fixed synthetic content only: no order,
// invoice number, price list, network or storage is read or written, and nothing is recorded.
// The page is a fake receipt drawn by the same renderer as real receipts, a pattern under it and a
// frame around the whole. Pixels are pure black or white, so the receipt path prints them unchanged.
import { MAX_HEIGHT, renderReceiptImage } from './receipt-render.mjs';
import { adenTime } from './receipt-model.mjs';

export const TEST_TITLE = 'اختبار — ليس فاتورة';
export const TEST_KINDS = Object.freeze({ short: 'نموذج قصير', long: 'نموذج طويل' });
export const LONG_ROWS = 80; // about 35 cm of paper: enough to show gaps between raster bands
export const GRAY_STEPS = 9; // 0/8 to 8/8 ink, left to right
export const PATTERN_HEIGHT = 248;
const FRAME = 2;
const INSET = 16; // clear of the frame
const BAYER = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]; // 4 × 4 ordered dither

function fail(message) {
  throw new TypeError('printer test: ' + message);
}

/** The fake receipt. `at` is the device time in ms, printed in Asia/Aden like real receipts. */
export function printerTestModel(kind, { at } = {}) {
  if (!Object.prototype.hasOwnProperty.call(TEST_KINDS, kind)) fail('unknown page');
  if (!Number.isSafeInteger(at) || at < 0 || at > 253402300799999 - 86400000) fail('time is required');
  const long = kind === 'long';
  return {
    title: TEST_TITLE,
    subtitle: 'فريش فرايز | Fresh Fries — ' + TEST_KINDS[kind],
    meta: [
      { label: 'وقت الاختبار', value: adenTime(at) },
      { label: 'أرقام إنجليزية', value: '0123456789' },
      { label: 'أرقام عربية', value: '٠١٢٣٤٥٦٧٨٩' },
    ],
    lines: long
      ? Array.from({ length: LONG_ROWS }, (_, i) => ({ name: 'سطر اختبار متتابع', quantity: String(i + 1), amount: String(i + 1) + ' / ' + LONG_ROWS }))
      : [
        { name: 'صنف وهمي للاختبار', quantity: '2', amount: '1,000', notes: ['ملاحظة وهمية: بدون بصل'] },
        { name: 'صنف وهمي باسم طويل للتأكد من التفاف النص العربي على سطرين دون قص الحروف', quantity: '1', amount: '2,345.50' },
      ],
    totals: long
      ? [{ label: 'آخر سطر متوقع', value: String(LONG_ROWS), strong: true }]
      : [{ label: 'مجموع وهمي', value: '3,345.50', strong: true }],
    footer: [TEST_TITLE, 'لم يُسجل أي طلب أو فاتورة أو تحصيل.'],
  };
}

/** Black runs of the pattern as [x, y, width, height], relative to its own top. */
export function patternRects(width) {
  const left = INSET, right = width - INSET, rects = [];
  // 1. Ruler: a tick every 8 dots (1 mm), a longer one every 80 dots (1 cm).
  for (let x = left, i = 0; x < right; x += 8, i++) rects.push([x, 0, 1, i % 10 === 0 ? 24 : i % 5 === 0 ? 16 : 10]);
  // 2. Horizontal lines 1, 1, 2 and 3 dots thick.
  let y = 36;
  for (const t of [1, 1, 2, 3]) { rects.push([left, y, right - left, t]); y += t + 7; }
  // 3. Vertical 1-dot lines with 1, 2, 3 and 7 white dots between them, one quarter each.
  const quarter = Math.floor((right - left) / 4);
  [2, 3, 4, 8].forEach((step, q) => { for (let x = 0; x < quarter - 8; x += step) rects.push([left + q * quarter + x, 80, 1, 56]); });
  return rects;
}

/** Gray ramp: GRAY_STEPS equal blocks from white to black, as ordered dots. */
export function rampInk(x, y, width) {
  const span = width - 2 * INSET, dx = x - INSET;
  if (dx < 0 || dx >= span) return false;
  const step = Math.floor(dx * GRAY_STEPS / span);
  return BAYER[(y & 3) * 4 + (x & 3)] < step * 16 / (GRAY_STEPS - 1);
}

/** The full test page as an RGBA image: frame, fake receipt, pattern, and black side bars. */
export function printerTestImage(kind, { paper = 80, at, createCanvas } = {}) {
  const receipt = renderReceiptImage(printerTestModel(kind, { at }), { paper, createCanvas });
  const width = receipt.width, top = FRAME, patternTop = top + receipt.height, height = patternTop + PATTERN_HEIGHT;
  if (height > MAX_HEIGHT) fail('page is too tall');
  const data = new Uint8ClampedArray(width * height * 4).fill(255);
  const ink = (x, y) => { const p = (y * width + x) * 4; data[p] = data[p + 1] = data[p + 2] = 0; };
  const fill = ([x, y, w, h]) => { for (let yy = y; yy < y + h; yy++) for (let xx = x; xx < x + w; xx++) ink(xx, yy); };
  data.set(receipt.data, top * width * 4);
  for (const [x, y, w, h] of patternRects(width)) fill([x, patternTop + y, w, h]);
  for (let y = 152; y < 232; y++) for (let x = INSET; x < width - INSET; x++) if (rampInk(x, y, width)) ink(x, patternTop + y);
  // Frame at the very edge of the printable width; its unbroken sides also reveal gaps and drift.
  fill([0, 0, width, FRAME]);
  fill([0, height - FRAME, width, FRAME]);
  fill([0, 0, FRAME, height]);
  fill([width - FRAME, 0, FRAME, height]);
  return { width, height, data };
}
