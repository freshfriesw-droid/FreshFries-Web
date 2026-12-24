// Negative controls for the D3 receipt renderer: each mutant must make the unit tests fail.
// node pos/print/receipt-render.mutants.mjs  (works on a temporary copy; the source is never modified)
import { readFile, writeFile, mkdtemp, copyFile, rm } from 'node:fs/promises';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const here = new URL('.', import.meta.url).pathname;
const source = await readFile(join(here, 'receipt-render.mjs'), 'utf8');
const mutants = {
  'unknown fields accepted': ["if (!required.includes(k) && !optional.includes(k)) fail(", "if (false) fail("],
  'non-string values accepted': ["if (typeof value !== 'string') fail(", "if (value == null) fail("],
  'length limit off by one': ['value.length > LIMITS.text', 'value.length > LIMITS.text + 1'],
  'bidi overrides accepted': ['\\u202a-\\u202e\\u2066-\\u2069', '\\u202a-\\u202d'],
  'empty receipt accepted': ["if (out.lines.length < 1 && out.totals.length < 1) fail('must have lines or totals');", ''],
  'line limit unchecked': ["if (value.length > max) fail(", "if (value.length > max * 2) fail("],
  'wrap overflows': ['if (measure(candidate) <= width) { line = candidate; continue; }', 'if (measure(candidate) <= width * 1.5) { line = candidate; continue; }'],
  'long word not split': ['if (measure(word) <= width) return word;', 'return word;'],
  'no value column reserve': ['const labelWidth = inner - valueWidth - 12;', 'const labelWidth = inner;'],
  'margin dropped': ['const right = width - MARGIN, left = MARGIN', 'const right = width, left = 0'],
  'height limit unchecked': ["if (height > MAX_HEIGHT) fail(", "if (false) fail("],
  'values drawn RTL': ["align: 'left', dir: 'ltr' }", "align: 'left' }"],
  'no paper background': ["ctx.fillStyle = '#fff';\n  ctx.fillRect(0, 0, layout.width, layout.height);", "ctx.fillStyle = '#fff';"],
  'notes dropped': ["for (const n of l.notes) for", "for (const n of []) for"],
  'paper 58 width wrong': ["const width = PAPER_DOTS[paper];", "const width = 576;"],
};
const dir = await mkdtemp(join(tmpdir(), 'ff360-receipt-mutants-'));
let survived = 0;
try {
  for (const f of ['receipt-render.test.mjs', 'escpos-raster.mjs']) await copyFile(join(here, f), join(dir, f));
  for (const [name, [from, to]] of Object.entries(mutants)) {
    if (source.split(from).length !== 2) throw new Error('mutant anchor not unique or missing: ' + name);
    await writeFile(join(dir, 'receipt-render.mjs'), source.replace(from, to));
    const run = spawnSync(process.execPath, ['--test', join(dir, 'receipt-render.test.mjs')], { encoding: 'utf8' });
    const killed = run.status !== 0;
    if (!killed) survived++;
    console.log((killed ? 'KILLED   ' : 'SURVIVED ') + name);
  }
  await writeFile(join(dir, 'receipt-render.mjs'), source);
  const clean = spawnSync(process.execPath, ['--test', join(dir, 'receipt-render.test.mjs')], { encoding: 'utf8' });
  if (clean.status !== 0) throw new Error('unmutated copy must pass');
} finally {
  await rm(dir, { recursive: true, force: true });
}
console.log(Object.keys(mutants).length - survived + '/' + Object.keys(mutants).length + ' mutants killed');
process.exit(survived ? 1 : 0);
