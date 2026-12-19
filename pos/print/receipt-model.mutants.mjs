// Negative controls for the D3/F7 development receipt adapter: each mutant must make its tests fail.
// node pos/print/receipt-model.mutants.mjs  (works on a temporary copy; the source is never modified)
import { readFile, writeFile, mkdtemp, copyFile, rm } from 'node:fs/promises';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const here = new URL('.', import.meta.url).pathname;
const source = await readFile(join(here, 'receipt-model.mjs'), 'utf8');
const mutants = {
  'line penny check dropped': ["if (BigInt(x.quantity) * unit !== total) fail(", "if (false) fail("],
  'subtotal check dropped': ["if (subtotal !== t.items_subtotal) fail(", "if (false) fail("],
  'total check dropped': ["if (t.items_subtotal + t.delivery_fee !== t.total) fail(", "if (false) fail("],
  'derived totals unchecked': ["if (t.net_collected !== t.collected - t.refunded || t.uncollected_before_refunds !== t.total - t.collected) fail(", "if (t.net_collected !== t.collected - t.refunded) fail("],
  'method refund limit dropped': ["if (f > p) fail(", "if (false) fail("],
  'methods sum unchecked': ["if (paid !== t.collected || refund !== t.refunded) fail(", "if (paid !== t.collected) fail("],
  'extra method accepted': ["Object.keys(r.methods).length !== METHODS.length", "Object.keys(r.methods).length < METHODS.length"],
  'commercial number accepted': ["!TECHNICAL.test(r.technical_number)", "!r.technical_number"],
  'future receipt accepted': ["if (issued.us > statusAt.us) fail(", "if (false) fail("],
  'ordered by milliseconds only': ["if (issued.us > statusAt.us) fail(", "if (issued.ms > statusAt.ms) fail("],
  'microsecond digits dropped': ["micro = int(fraction.slice(3))", "micro = 0"],
  'microseconds not scaled': ["BigInt(at) * 1000n + BigInt(micro)", "BigInt(at) + BigInt(micro)"],
  'microseconds in floating point': ["BigInt(at) * 1000n + BigInt(micro)", "at * 1000 + micro"],
  'loose amount format': ["(?:\\.[0-9]{1,2})?$/", "(?:\\.[0-9]+)?$/"],
  'quantity not integer': ["!Number.isInteger(x.quantity)", "!(x.quantity > 0)"],
  'unsafe name accepted': ["x.name.length > MAX_NAME || UNSAFE.test(x.name)", "x.name.length > MAX_NAME"],
  'device time zone': ["d.getUTCHours()", "d.getHours()"],
  'computed total printed': ["({ label, value: r[k], strong: k === 'total' })", "({ label, value: k === 'total' ? String((t.items_subtotal + t.delivery_fee) / 100n) : r[k], strong: k === 'total' })"],
  'wrong strong row': ["strong: k === 'total'", "strong: k === 'collected'"],
  'unit price note dropped': ["notes: ['سعر الوحدة: ' + x.unit_price]", "notes: []"],
  'zone-less timestamp accepted': ["(?:(Z)|([+-])(\\d{2}):(\\d{2}))$/", "(?:(Z)|([+-])(\\d{2}):(\\d{2}))?$/"],
  'calendar not checked': ["y < 2000 || new Date(local).toISOString().slice(0, 19) !== value.slice(0, 19)", "y < 2000"],
  'old years accepted': ["y < 2000 || new Date", "y < 0 || new Date"],
  'offset sign ignored': ["(m[9] === '-' ? -1 : 1) * ", ""],
  'offset bound dropped': ["if (oh > 14 || om > 59) fail(", "if (false) fail("],
  'fraction digits unbounded': ["(?:\\.(\\d{1,6}))?", "(?:\\.(\\d+))?"],
  'milliseconds dropped': ["Date.UTC(y, mo - 1, d, h, mi, s, ms)", "Date.UTC(y, mo - 1, d, h, mi, s, 0)"],
};
const dir = await mkdtemp(join(tmpdir(), 'ff360-receipt-model-mutants-'));
let survived = 0;
try {
  for (const f of ['receipt-model.test.mjs', 'receipt-render.mjs', 'escpos-raster.mjs']) await copyFile(join(here, f), join(dir, f));
  for (const [name, [from, to]] of Object.entries(mutants)) {
    if (source.split(from).length !== 2) throw new Error('mutant anchor not unique or missing: ' + name);
    await writeFile(join(dir, 'receipt-model.mjs'), source.replace(from, to));
    const run = spawnSync(process.execPath, ['--test', join(dir, 'receipt-model.test.mjs')], { encoding: 'utf8' });
    const killed = run.status !== 0;
    if (!killed) survived++;
    console.log((killed ? 'KILLED   ' : 'SURVIVED ') + name);
  }
  await writeFile(join(dir, 'receipt-model.mjs'), source);
  const clean = spawnSync(process.execPath, ['--test', join(dir, 'receipt-model.test.mjs')], { encoding: 'utf8' });
  if (clean.status !== 0) throw new Error('unmutated copy must pass');
} finally {
  await rm(dir, { recursive: true, force: true });
}
console.log(Object.keys(mutants).length - survived + '/' + Object.keys(mutants).length + ' mutants killed');
process.exit(survived ? 1 : 0);
