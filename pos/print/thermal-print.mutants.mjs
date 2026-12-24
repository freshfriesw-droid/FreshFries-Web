// Negative controls for the D3 thermal-print glue and the bundle builder: each mutant must fail
// thermal-print.test.mjs. Works on a temporary copy; the bundle is rebuilt from the mutated
// source first, so only behaviour (not the drift check) can kill a glue mutant.
// node pos/print/thermal-print.mutants.mjs
import { readFile, writeFile, mkdtemp, mkdir, copyFile, rm } from 'node:fs/promises';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const here = new URL('.', import.meta.url).pathname;
const files = ['escpos-raster.mjs', 'receipt-render.mjs', 'receipt-model.mjs', 'printer-test.mjs', 'sheet-model.mjs', 'native-printer.mjs', 'thermal-print.mjs', 'build-runtime.mjs', 'thermal-print.test.mjs'];
const mutants = {
  'sheet-model.mjs': {
    'notes dropped': ["notes: [...(priced ? ['سعر الوحدة: ' + line.unit_price] : []), ...noteParts(line.notes, 'line ' + i + ' note', MAX_NOTES)]", "notes: priced ? ['سعر الوحدة: ' + line.unit_price] : []"],
    'long note cut': ["if (parts.length > max) fail(where + ' is too long to print whole');", 'parts.length = Math.min(parts.length, max);'],
    'unit price without total accepted': ["if ((line.unit_price === undefined) !== (line.line_total === undefined)) fail('line ' + i + ' needs both prices or neither');", ''],
    'fractional quantity accepted': ['!Number.isSafeInteger(line.quantity)', '!Number.isFinite(line.quantity)'],
    'empty sheet accepted': ["if (!sheet.lines.length && !sheet.after?.length) fail('has nothing to print');", ''],
    'closing lines dropped': ["[sheet.foot ?? []].flat()", "[sheet.foot ?? []].flat().slice(0, 1)"],
    'first total not marked': ['...(i === 0 ? { strong: true } : {})', ''],
  },
  'printer-test.mjs': {
    'title without the not-an-invoice mark': ["export const TEST_TITLE = 'اختبار — ليس فاتورة';", "export const TEST_TITLE = 'فاتورة';"],
    'any page kind accepted': ["if (!Object.prototype.hasOwnProperty.call(TEST_KINDS, kind)) fail('unknown page');", ''],
    'right frame missing': ['  fill([width - FRAME, 0, FRAME, height]);\n', ''],
    'frame does not reach the edge': ['  fill([0, 0, FRAME, height]);\n', '  fill([4, 0, FRAME, height]);\n'],
    'thin lines doubled': ['for (const t of [1, 1, 2, 3])', 'for (const t of [2, 2, 2, 3])'],
    'gray ramp flat': ['step * 16 / (GRAY_STEPS - 1)', '8'],
    'long page short': ['export const LONG_ROWS = 80;', 'export const LONG_ROWS = 8;'],
  },
  'thermal-print.mjs': {
    'cut sent to a tear-bar printer': ['export const THERMAL_CUT = false;', 'export const THERMAL_CUT = true;'],
    'wrong default paper': ['export const THERMAL_PAPER = 80;', 'export const THERMAL_PAPER = 58;'],
    'paper option ignored': ['renderReceiptImage(model, { paper, createCanvas })', 'renderReceiptImage(model, { paper: 80, createCanvas })'],
    'any paper accepted': ["if (paper !== 80 && paper !== 58) fail('paper must be 80 or 58');", ''],
    'no feed after the receipt': ['export const THERMAL_FEED_LINES = 4;', 'export const THERMAL_FEED_LINES = 0;'],
    'receipt not validated': ['const model = developmentReceiptModel(r, { asOf, branchName });', 'const model = { title: String(r.technical_number), lines: [{ name: String(r.lines?.[0]?.name || "x").replace(/[\\u202a-\\u202e]/g, ""), quantity: "1", amount: "0" }] };'],
    'printer offered without a bridge': ['if (!bridge) return null;', 'if (!bridge && scope.none) return null;'],
  },
  'build-runtime.mjs': {
    'unknown export syntax copied': ["if (!exp) throw Error(file + ': unsupported module syntax: ' + line);", 'if (!exp) { body.push(line); continue; }'],
    'missing import target accepted': ["if (!from) throw Error(file + ': imports ' + imp[2] + ' before it is bundled');", "if (!from) { body.push(line); continue; }"],
    'unexported import accepted': ["if (!from.names.includes(name)) throw Error(", 'if (false) throw Error('],
    'dynamic import allowed': [" || /\\bimport\\s*\\(/.test(line)", ''],
    'missing final newline accepted': ["if (!text.endsWith('\\n') || text.includes('\\r'))", "if (text.includes('\\r'))"],
    'entry exports not checked': ["for (const name of ENTRY_EXPORTS) if (!entry.names.includes(name)) throw Error('entry does not export ' + name);", ''],
  },
};
const sources = Object.fromEntries(await Promise.all(files.map(async f => [f, await readFile(join(here, f), 'utf8')])));
const dir = await mkdtemp(join(tmpdir(), 'ff360-thermal-mutants-'));
const pos = join(dir, 'pos', 'print');
let survived = 0, total = 0;
const run = () => {
  const b = spawnSync(process.execPath, [join(pos, 'build-runtime.mjs')], { encoding: 'utf8' });
  if (b.status !== 0) return { status: 1 };
  return spawnSync(process.execPath, ['--test', join(pos, 'thermal-print.test.mjs')], { encoding: 'utf8' });
};
try {
  await mkdir(pos, { recursive: true });
  await mkdir(join(dir, 'scripts'));
  for (const f of files) await writeFile(join(pos, f), sources[f]);
  if (run().status !== 0) throw new Error('unmutated copy must pass');
  for (const [file, list] of Object.entries(mutants)) {
    for (const [name, [from, to]] of Object.entries(list)) {
      total++;
      if (sources[file].split(from).length !== 2) throw new Error('mutant anchor not unique or missing: ' + name);
      await writeFile(join(pos, file), sources[file].replace(from, to));
      const killed = run().status !== 0;
      if (!killed) survived++;
      console.log((killed ? 'KILLED   ' : 'SURVIVED ') + file + ': ' + name);
    }
    await writeFile(join(pos, file), sources[file]);
  }
} finally {
  await rm(dir, { recursive: true, force: true });
}
console.log(total - survived + '/' + total + ' mutants killed');
process.exit(survived ? 1 : 0);
