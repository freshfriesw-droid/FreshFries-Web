// FF360 D3 (#369): turn a rendered receipt image into ESC/POS raster bytes.
// Pure module: no DOM, no network, no storage. Arabic receipts are printed as images because
// printer code pages do not shape Arabic or order right-to-left text.

/** Printable width in dots at 203 dpi: 80 mm paper prints 72 mm, 58 mm paper prints 48 mm. */
export const PAPER_DOTS = Object.freeze({ 80: 576, 58: 384 });

const ESC = 0x1b;
const GS = 0x1d;
const MAX_HEIGHT = 20000; // about 2.5 m of paper: anything taller is a rendering bug, not a receipt
const MIN_BAND = 8;
const MAX_BAND = 255;
const ROW_BYTES = new Set(Object.values(PAPER_DOTS).map(d => d / 8)); // 48 or 72

function fail(message) {
  throw new RangeError('escpos-raster: ' + message);
}

function checkImage(image) {
  if (!image || typeof image !== 'object') fail('image must be an object with width, height and data');
  const { width, height, data } = image;
  if (!Number.isSafeInteger(width) || width < 1) fail('width must be a positive integer');
  if (!Number.isSafeInteger(height) || height < 1 || height > MAX_HEIGHT) fail('height must be 1..' + MAX_HEIGHT);
  if (!(data instanceof Uint8ClampedArray || data instanceof Uint8Array)) fail('data must be RGBA bytes');
  if (data.length !== width * height * 4) fail('data length must be width * height * 4');
}

/** Luminance 0..255 of one RGBA pixel composited over white paper. */
// Integer weights (BT.601 x 1000) so that gray v maps to exactly v: no floating-point drift at the threshold.
function luminance(data, i) {
  const lum = (299 * data[i] + 587 * data[i + 1] + 114 * data[i + 2]) / 1000;
  return 255 - (data[i + 3] * (255 - lum)) / 255;
}

/**
 * Convert an RGBA image to a 1-bit bitmap (1 = burn a dot = black).
 * options.threshold: 1..255, a pixel darker than this is black (default 128).
 * options.dither: 'none' (default) or 'floyd-steinberg'.
 * Returns { width, height, bits: Uint8Array(width * height) of 0/1 }.
 */
export function toMonochrome(image, options = {}) {
  checkImage(image);
  const threshold = options.threshold ?? 128;
  const dither = options.dither ?? 'none';
  if (!Number.isInteger(threshold) || threshold < 1 || threshold > 255) fail('threshold must be 1..255');
  if (dither !== 'none' && dither !== 'floyd-steinberg') fail('dither must be none or floyd-steinberg');
  const { width, height, data } = image;
  const bits = new Uint8Array(width * height);
  if (dither === 'none') {
    for (let p = 0; p < width * height; p++) bits[p] = luminance(data, p * 4) < threshold ? 1 : 0;
    return { width, height, bits };
  }
  const level = new Float32Array(width * height);
  for (let p = 0; p < width * height; p++) level[p] = luminance(data, p * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const p = y * width + x;
      const black = level[p] < threshold;
      bits[p] = black ? 1 : 0;
      const err = level[p] - (black ? 0 : 255);
      if (x + 1 < width) level[p + 1] += err * 7 / 16;
      if (y + 1 < height) {
        if (x > 0) level[p + width - 1] += err * 3 / 16;
        level[p + width] += err * 5 / 16;
        if (x + 1 < width) level[p + width + 1] += err * 1 / 16;
      }
    }
  }
  return { width, height, bits };
}

/**
 * Encode a 1-bit bitmap as a complete ESC/POS print job. `bits` must hold only 0 (paper) or
 * 1 (ink), one byte per dot, row by row, as toMonochrome returns it; any other value is rejected.
 * Job layout: ESC @, then GS v 0 raster bands (MSB = leftmost dot), then ESC d feed, then an optional GS V cut.
 * options.paper: 80 (default) or 58. The bitmap is centred if narrower than the printable width.
 * options.bandHeight: rows per GS v 0 command, 8..255 (default 128; small bands suit small printer buffers).
 * options.feedLines: 0..255 lines fed after the image (default 4). options.cut: false (default) or true.
 */
export function encodeRasterJob(bitmap, options = {}) {
  const paper = options.paper ?? 80;
  const dots = PAPER_DOTS[paper];
  if (!dots) fail('paper must be 80 or 58');
  const bandHeight = options.bandHeight ?? 128;
  const feedLines = options.feedLines ?? 4;
  const cut = options.cut ?? false;
  if (!Number.isInteger(bandHeight) || bandHeight < MIN_BAND || bandHeight > MAX_BAND) fail('bandHeight must be ' + MIN_BAND + '..' + MAX_BAND);
  if (!Number.isInteger(feedLines) || feedLines < 0 || feedLines > 255) fail('feedLines must be 0..255');
  if (typeof cut !== 'boolean') fail('cut must be a boolean');
  if (!bitmap || !(bitmap.bits instanceof Uint8Array)) fail('bitmap must come from toMonochrome');
  const { width, height, bits } = bitmap;
  if (!Number.isSafeInteger(width) || width < 1 || width > dots) fail('bitmap width must be 1..' + dots + ' dots for ' + paper + ' mm paper');
  if (!Number.isSafeInteger(height) || height < 1 || height > MAX_HEIGHT) fail('bitmap height must be 1..' + MAX_HEIGHT);
  if (bits.length !== width * height) fail('bits length must be width * height');

  const rowBytes = dots / 8;
  const offset = Math.floor((dots - width) / 2);
  const bands = Math.ceil(height / bandHeight);
  const total = 2 + bands * 8 + rowBytes * height + 3 + (cut ? 4 : 0);
  const out = new Uint8Array(total);
  let o = 0;
  out[o++] = ESC; out[o++] = 0x40; // ESC @: initialise
  for (let top = 0; top < height; top += bandHeight) {
    const rows = Math.min(bandHeight, height - top);
    out[o++] = GS; out[o++] = 0x76; out[o++] = 0x30; out[o++] = 0; // GS v 0, normal density
    out[o++] = rowBytes & 0xff; out[o++] = rowBytes >> 8;
    out[o++] = rows & 0xff; out[o++] = rows >> 8;
    for (let y = top; y < top + rows; y++) {
      const src = y * width;
      for (let x = 0; x < width; x++) {
        const v = bits[src + x];
        if (v > 1) fail('bits must be 0 or 1');
        if (v) {
          const dot = offset + x;
          out[o + (dot >> 3)] |= 0x80 >> (dot & 7);
        }
      }
      o += rowBytes;
    }
  }
  out[o++] = ESC; out[o++] = 0x64; out[o++] = feedLines; // ESC d n: print and feed n lines
  if (cut) { out[o++] = GS; out[o++] = 0x56; out[o++] = 0x42; out[o++] = 0; } // GS V 66 0: feed and partial cut
  if (o !== total) fail('internal length mismatch');
  return out;
}

/** Convenience: RGBA image -> ESC/POS job bytes. Options of both steps are accepted. */
// The image width is checked against the paper before any per-pixel buffer is allocated.
export function buildReceiptJob(image, options = {}) {
  const paper = options.paper ?? 80;
  const dots = PAPER_DOTS[paper];
  if (!dots) fail('paper must be 80 or 58');
  const width = image?.width;
  if (!Number.isSafeInteger(width) || width < 1 || width > dots) fail('image width must be 1..' + dots + ' dots for ' + paper + ' mm paper');
  return encodeRasterJob(toMonochrome(image, options), options);
}

/**
 * Strict decoder for exactly what encodeRasterJob emits (tests and golden comparisons).
 * Rejects, before allocating anything for a band: a row width other than 48 or 72 bytes
 * (58 or 80 mm), a band of 0 or more than 255 rows, and a total height above MAX_HEIGHT.
 * Returns { dots, height, bits, bands, feedLines, cut }.
 */
export function decodeRasterJob(bytes) {
  if (!(bytes instanceof Uint8Array)) fail('bytes must be a Uint8Array');
  let o = 0;
  const need = n => { if (o + n > bytes.length) fail('truncated job at byte ' + o); };
  need(2);
  if (bytes[o] !== ESC || bytes[o + 1] !== 0x40) fail('job must start with ESC @');
  o += 2;
  let dots = 0, height = 0;
  const rows = [], bands = [];
  while (o < bytes.length && bytes[o] === GS && bytes[o + 1] === 0x76) {
    need(8);
    if (bytes[o + 2] !== 0x30 || bytes[o + 3] !== 0) fail('only GS v 0 with m = 0 is expected');
    const rowBytes = bytes[o + 4] | (bytes[o + 5] << 8);
    const bandRows = bytes[o + 6] | (bytes[o + 7] << 8);
    if (!ROW_BYTES.has(rowBytes)) fail('row width must be 48 or 72 bytes');
    if (bandRows < 1 || bandRows > MAX_BAND) fail('band rows must be 1..' + MAX_BAND);
    if (height + bandRows > MAX_HEIGHT) fail('height above ' + MAX_HEIGHT);
    if (dots && rowBytes * 8 !== dots) fail('band width changed');
    dots = rowBytes * 8;
    o += 8;
    need(rowBytes * bandRows);
    for (let r = 0; r < bandRows; r++) {
      const row = new Uint8Array(dots);
      for (let d = 0; d < dots; d++) row[d] = (bytes[o + (d >> 3)] >> (7 - (d & 7))) & 1;
      rows.push(row);
      o += rowBytes;
    }
    bands.push(bandRows);
    height += bandRows;
  }
  if (!height) fail('no raster band');
  need(3);
  if (bytes[o] !== ESC || bytes[o + 1] !== 0x64) fail('expected ESC d after raster');
  const feedLines = bytes[o + 2];
  o += 3;
  let cut = false;
  if (o < bytes.length) {
    if (bytes[o] !== GS || bytes.length - o !== 4) fail('unexpected trailing bytes');
    if (bytes[o] !== GS || bytes[o + 1] !== 0x56 || bytes[o + 2] !== 0x42 || bytes[o + 3] !== 0) fail('unexpected trailing bytes');
    cut = true;
    o += 4;
  }
  if (o !== bytes.length) fail('unexpected trailing bytes');
  const bits = new Uint8Array(dots * height);
  rows.forEach((row, y) => bits.set(row, y * dots));
  return { dots, height, bits, bands, feedLines, cut };
}
