// node --test pos/print/escpos-raster.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { PAPER_DOTS, toMonochrome, encodeRasterJob, buildReceiptJob, decodeRasterJob } from './escpos-raster.mjs';

function image(width, height, paint = () => [255, 255, 255, 255]) {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) data.set(paint(x, y), (y * width + x) * 4);
  return { width, height, data };
}
const black = [0, 0, 0, 255];
const white = [255, 255, 255, 255];
const gray = v => [v, v, v, 255];

// Deterministic pseudo-random generator so the round-trip test is reproducible.
function lcg(seed) {
  let s = seed >>> 0;
  return () => (s = (Math.imul(s, 1664525) + 1013904223) >>> 0) / 2 ** 32;
}

test('printable widths at 203 dpi', () => {
  assert.deepEqual({ ...PAPER_DOTS }, { 80: 576, 58: 384 });
  assert.ok(Object.isFrozen(PAPER_DOTS));
});

test('byte-exact job for one black row on 58 mm paper', () => {
  const job = buildReceiptJob(image(384, 1, x => (x === 0 || x === 383 ? black : white)), { paper: 58, feedLines: 3 });
  assert.deepEqual([...job.subarray(0, 10)], [0x1b, 0x40, 0x1d, 0x76, 0x30, 0, 48, 0, 1, 0]);
  const row = job.subarray(10, 58);
  assert.equal(row[0], 0x80, 'leftmost dot is the most significant bit');
  assert.equal(row[47], 0x01, 'rightmost dot is the least significant bit of the last byte');
  assert.ok(row.subarray(1, 47).every(b => b === 0));
  assert.deepEqual([...job.subarray(58)], [0x1b, 0x64, 3], 'feed, and no cut by default');
  assert.equal(job.length, 61);
});

test('80 mm rows are 72 bytes wide', () => {
  const job = buildReceiptJob(image(576, 2, () => black));
  assert.deepEqual([...job.subarray(2, 10)], [0x1d, 0x76, 0x30, 0, 72, 0, 2, 0]);
  assert.ok(job.subarray(10, 10 + 144).every(b => b === 0xff));
});

test('transparent pixels are paper, not ink', () => {
  const { bits } = toMonochrome(image(2, 1, x => (x === 0 ? [0, 0, 0, 0] : [0, 0, 0, 255])));
  assert.deepEqual([...bits], [0, 1]);
});

test('half-transparent black composites over white', () => {
  // alpha 128 -> 255 - 128 = 127 (darker than 128: ink); alpha 127 -> 128 (not darker: paper).
  const { bits } = toMonochrome(image(2, 1, x => [0, 0, 0, x === 0 ? 128 : 127]), { threshold: 128 });
  assert.deepEqual([...bits], [1, 0]);
});

test('threshold boundary: strictly darker than the threshold burns a dot', () => {
  const { bits } = toMonochrome(image(3, 1, x => gray([127, 128, 129][x])), { threshold: 128 });
  assert.deepEqual([...bits], [1, 0, 0]);
});

test('colour uses perceptual luminance', () => {
  // Pure blue is dark (29), pure yellow is light (226).
  const { bits } = toMonochrome(image(2, 1, x => (x === 0 ? [0, 0, 255, 255] : [255, 255, 0, 255])));
  assert.deepEqual([...bits], [1, 0]);
});

test('narrower images are centred on the paper', () => {
  const job = buildReceiptJob(image(380, 1, x => (x === 0 ? black : white)), { paper: 58 });
  const decoded = decodeRasterJob(job);
  assert.equal(decoded.dots, 384);
  assert.equal(decoded.bits.indexOf(1), 2, '(384 - 380) / 2 = 2 dots of margin');
});

test('tall images are split into bands of at most bandHeight rows', () => {
  const job = buildReceiptJob(image(384, 300, (x, y) => (x === y % 384 ? black : white)), { paper: 58, bandHeight: 128 });
  const decoded = decodeRasterJob(job);
  assert.deepEqual(decoded.bands, [128, 128, 44]);
  assert.equal(decoded.height, 300);
  for (let y = 0; y < 300; y++) assert.equal(decoded.bits[y * 384 + y], 1);
  assert.equal(decoded.bits.reduce((a, b) => a + b, 0), 300);
});

test('optional cut and zero feed', () => {
  const job = buildReceiptJob(image(576, 1), { feedLines: 0, cut: true });
  assert.deepEqual([...job.subarray(job.length - 7)], [0x1b, 0x64, 0, 0x1d, 0x56, 0x42, 0]);
  const decoded = decodeRasterJob(job);
  assert.equal(decoded.cut, true);
  assert.equal(decoded.feedLines, 0);
});

test('invalid input is rejected, never truncated', () => {
  const ok = image(576, 1);
  const bad = [
    [() => toMonochrome(null), /object/],
    [() => toMonochrome({ width: 2, height: 1, data: new Uint8ClampedArray(4) }), /length/],
    [() => toMonochrome({ width: 0, height: 1, data: new Uint8ClampedArray(0) }), /width/],
    [() => toMonochrome({ width: 1, height: 20001, data: new Uint8ClampedArray(80004) }), /height/],
    [() => toMonochrome({ width: 1, height: 1, data: [0, 0, 0, 0] }), /RGBA/],
    [() => toMonochrome(ok, { threshold: 0 }), /threshold/],
    [() => toMonochrome(ok, { threshold: 1.5 }), /threshold/],
    [() => toMonochrome(ok, { dither: 'atkinson' }), /dither/],
    [() => buildReceiptJob(image(577, 1)), /width/],
    [() => buildReceiptJob(image(385, 1), { paper: 58 }), /width/],
    [() => buildReceiptJob(ok, { paper: 76 }), /paper/],
    [() => buildReceiptJob(ok, { bandHeight: 7 }), /bandHeight/],
    [() => buildReceiptJob(ok, { bandHeight: 256 }), /bandHeight/],
    [() => buildReceiptJob(ok, { feedLines: 256 }), /feedLines/],
    [() => buildReceiptJob(ok, { cut: 'yes' }), /cut/],
    [() => encodeRasterJob({ width: 576, height: 1, bits: [0] }), /toMonochrome/],
    [() => encodeRasterJob({ width: 576, height: 2, bits: new Uint8Array(576) }), /bits length/],
  ];
  for (const [fn, message] of bad) assert.throws(fn, message);
});

test('decoder rejects anything the encoder would not emit', () => {
  const job = buildReceiptJob(image(384, 2), { paper: 58 });
  assert.throws(() => decodeRasterJob(job.subarray(0, job.length - 1)), /truncated/);
  assert.throws(() => decodeRasterJob(Uint8Array.of(...job, 0)), /trailing/);
  const noInit = job.slice(); noInit[1] = 0;
  assert.throws(() => decodeRasterJob(noInit), /ESC @/);
  const density = job.slice(); density[5] = 1;
  assert.throws(() => decodeRasterJob(density), /m = 0/);
  assert.throws(() => decodeRasterJob(Uint8Array.of(0x1b, 0x40, 0x1b, 0x64, 0)), /no raster/);
});

// Hand-built raster jobs: ESC @, the given bands (header + zero rows), ESC d 0.
function rawJob(bands) {
  const parts = [0x1b, 0x40];
  for (const [rowBytes, rows] of bands) {
    parts.push(0x1d, 0x76, 0x30, 0, rowBytes & 0xff, rowBytes >> 8, rows & 0xff, rows >> 8);
    for (let i = 0; i < rowBytes * rows; i++) parts.push(0);
  }
  parts.push(0x1b, 0x64, 0);
  return Uint8Array.from(parts);
}

test('decoder rejects band sizes and heights the encoder never emits', () => {
  assert.equal(decodeRasterJob(rawJob([[48, 1]])).height, 1, 'control: a valid one-row 58 mm job decodes');
  assert.equal(decodeRasterJob(rawJob([[72, 255], [72, 1]])).height, 256, 'control: a full band then one row');
  assert.throws(() => decodeRasterJob(rawJob([[0, 1]])), /row width/, 'zero-width row');
  assert.throws(() => decodeRasterJob(rawJob([[1, 1]])), /row width/, '8-dot width');
  assert.throws(() => decodeRasterJob(rawJob([[49, 1]])), /row width/, 'width between papers');
  assert.throws(() => decodeRasterJob(rawJob([[48, 0], [48, 1]])), /band rows/, 'zero-height band before a valid one');
  assert.throws(() => decodeRasterJob(rawJob([[48, 256]])), /band rows/, 'band above 255 rows');
  // Height check before allocation: headers claim 79 x 255 + 255 rows but the bytes are absent.
  const headers = [0x1b, 0x40];
  for (let i = 0; i < 79; i++) headers.push(0x1d, 0x76, 0x30, 0, 48, 0, 255, 0, ...new Uint8Array(48 * 255));
  headers.push(0x1d, 0x76, 0x30, 0, 48, 0, 255, 0);
  assert.throws(() => decodeRasterJob(Uint8Array.from(headers)), /height above 20000/);
});

test('encoder accepts only 0/1 bits; buildReceiptJob checks width before allocating', () => {
  const bits = new Uint8Array(8); bits[3] = 2;
  assert.throws(() => encodeRasterJob({ width: 8, height: 1, bits }), /0 or 1/);
  assert.throws(() => encodeRasterJob({ width: 577, height: 1, bits: new Uint8Array(577) }), /bitmap width must be 1\.\.576/);
  assert.throws(() => encodeRasterJob({ width: 385, height: 1, bits: new Uint8Array(385) }, { paper: 58 }), /bitmap width must be 1\.\.384/);
  const huge = { width: 1e6, height: 1, get data() { throw new Error('data must not be read'); } };
  assert.throws(() => buildReceiptJob(huge), /image width must be 1\.\.576/);
  assert.throws(() => buildReceiptJob({ width: 385, height: 1, data: new Uint8Array(385 * 4) }, { paper: 58 }), /1\.\.384/);
  assert.throws(() => buildReceiptJob(image(8, 1), { paper: 57 }), /paper/);
  assert.equal(buildReceiptJob(image(384, 1), { paper: 58 }).length, 61, 'control: full 58 mm width');
});

test('Floyd–Steinberg is deterministic and keeps mid-gray near half ink', () => {
  const img = image(384, 64, () => gray(128));
  const a = toMonochrome(img, { dither: 'floyd-steinberg' });
  const b = toMonochrome(img, { dither: 'floyd-steinberg' });
  assert.deepEqual(a.bits, b.bits);
  const ink = a.bits.reduce((s, v) => s + v, 0) / a.bits.length;
  assert.ok(ink > 0.45 && ink < 0.55, 'ink coverage ' + ink);
  const plain = toMonochrome(image(16, 16, () => gray(200)), { dither: 'floyd-steinberg' });
  assert.ok(plain.bits.some(v => v === 1), 'light gray still gets some dots when dithered');
  assert.ok(plain.bits.some(v => v === 0));
});

test('dithering keeps pure black and pure white exact', () => {
  const img = image(16, 4, x => (x < 8 ? black : white));
  const { bits } = toMonochrome(img, { dither: 'floyd-steinberg' });
  for (let y = 0; y < 4; y++) for (let x = 0; x < 16; x++) assert.equal(bits[y * 16 + x], x < 8 ? 1 : 0);
});

test('round trip: random bitmaps survive encode and decode on both papers', () => {
  const rnd = lcg(369);
  for (const paper of [80, 58]) {
    for (const [w, h, band] of [[PAPER_DOTS[paper], 257, 128], [PAPER_DOTS[paper] - 3, 31, 8], [17, 1, 255]]) {
      const bits = new Uint8Array(w * h).map(() => (rnd() < 0.3 ? 1 : 0));
      const job = encodeRasterJob({ width: w, height: h, bits }, { paper, bandHeight: band });
      const d = decodeRasterJob(job);
      const off = Math.floor((PAPER_DOTS[paper] - w) / 2);
      assert.equal(d.height, h);
      for (let y = 0; y < h; y++) {
        const row = d.bits.subarray(y * d.dots, (y + 1) * d.dots);
        assert.deepEqual(row.subarray(off, off + w), bits.subarray(y * w, (y + 1) * w));
        assert.ok(row.subarray(0, off).every(v => v === 0) && row.subarray(off + w).every(v => v === 0));
      }
    }
  }
});

test('module has no I/O: no imports, network, storage or DOM access', async () => {
  const { readFile } = await import('node:fs/promises');
  const src = await readFile(new URL('./escpos-raster.mjs', import.meta.url), 'utf8');
  for (const word of ['import ', 'fetch(', 'XMLHttpRequest', 'WebSocket', 'localStorage', 'indexedDB', 'document.', 'window.', 'navigator.']) {
    assert.ok(!src.includes(word), 'unexpected ' + word);
  }
});
