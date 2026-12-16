// Negative controls for #369: each mutant must make the unit tests fail.
// node pos/print/escpos-raster.mutants.mjs  (works on a temporary copy; the source is never modified)
import { readFile, writeFile, mkdtemp, copyFile, rm } from 'node:fs/promises';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const here = new URL('.', import.meta.url).pathname;
const source = await readFile(join(here, 'escpos-raster.mjs'), 'utf8');
const mutants = {
  'LSB-first packing': ['0x80 >> (dot & 7)', '0x01 << (dot & 7)'],
  'no centering': ['const offset = Math.floor((dots - width) / 2);', 'const offset = 0;'],
  'threshold <=': ['luminance(data, p * 4) < threshold ? 1 : 0', 'luminance(data, p * 4) <= threshold ? 1 : 0'],
  'alpha ignored': ['return 255 - (data[i + 3] * (255 - lum)) / 255;', 'return lum;'],
  'no initialise': ['out[o++] = ESC; out[o++] = 0x40;', 'out[o++] = ESC; out[o++] = 0x41;'],
  'fixed band rows': ['const rows = Math.min(bandHeight, height - top);', 'const rows = bandHeight;'],
  'dither error sign': ['const err = level[p] - (black ? 0 : 255);', 'const err = (black ? 0 : 255) - level[p];'],
  'width limit widened': ["width > dots) fail('bitmap width", "width > dots + 8) fail('bitmap width"],
  'cut on by default': ['const cut = options.cut ?? false;', 'const cut = options.cut ?? true;'],
  'feed ignored': ['out[o++] = feedLines;', 'out[o++] = 4;'],
  'decoder row width open': ["if (!ROW_BYTES.has(rowBytes)) fail", "if (!rowBytes) fail"],
  'decoder zero band': ['if (bandRows < 1 || bandRows > MAX_BAND)', 'if (bandRows > MAX_BAND)'],
  'decoder height unchecked': ["if (height + bandRows > MAX_HEIGHT) fail('height above ' + MAX_HEIGHT);", ''],
  'non-binary bits accepted': ["if (v > 1) fail('bits must be 0 or 1');", ''],
  'build width unchecked': ["if (!Number.isSafeInteger(width) || width < 1 || width > dots) fail('image width", "if (false) fail('image width"],
};
const dir = await mkdtemp(join(tmpdir(), 'ff360-escpos-mutants-'));
let survived = 0;
try {
  await copyFile(join(here, 'escpos-raster.test.mjs'), join(dir, 'escpos-raster.test.mjs'));
  for (const [name, [from, to]] of Object.entries(mutants)) {
    if (source.split(from).length !== 2) throw new Error('mutant anchor not unique or missing: ' + name);
    await writeFile(join(dir, 'escpos-raster.mjs'), source.replace(from, to));
    const run = spawnSync(process.execPath, ['--test', join(dir, 'escpos-raster.test.mjs')], { encoding: 'utf8' });
    const killed = run.status !== 0;
    if (!killed) survived++;
    console.log((killed ? 'KILLED   ' : 'SURVIVED ') + name);
  }
  await writeFile(join(dir, 'escpos-raster.mjs'), source);
  const clean = spawnSync(process.execPath, ['--test', join(dir, 'escpos-raster.test.mjs')], { encoding: 'utf8' });
  if (clean.status !== 0) throw new Error('unmutated copy must pass');
} finally {
  await rm(dir, { recursive: true, force: true });
}
console.log(Object.keys(mutants).length - survived + '/' + Object.keys(mutants).length + ' mutants killed');
process.exit(survived ? 1 : 0);
