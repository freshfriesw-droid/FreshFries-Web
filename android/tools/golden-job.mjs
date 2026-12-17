// Writes golden ESC/POS jobs from the real JavaScript encoder for the Android unit tests.
// node android/tools/golden-job.mjs   (synthetic stripes only; no receipt data)
import { mkdirSync, writeFileSync } from 'node:fs';
import { buildReceiptJob } from '../../pos/print/escpos-raster.mjs';

const out = new URL('../build/golden/', import.meta.url);
mkdirSync(out, { recursive: true });
for (const [paper, width, height, cut] of [[80, 576, 446, false], [58, 384, 479, true]]) {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    const v = (x >> 3) % 2 === (y >> 3) % 2 ? 0 : 255;
    data.set([v, v, v, 255], (y * width + x) * 4);
  }
  const job = buildReceiptJob({ width, height, data }, { paper, cut });
  writeFileSync(new URL('receipt-' + paper + '.bin', out), job);
  console.log('golden ' + paper + ' mm: ' + width + 'x' + height + ', ' + job.length + ' bytes');
}
