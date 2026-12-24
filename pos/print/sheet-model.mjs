// D3/F7: turn one cashier sheet (the same data the browser print window shows) into the renderer's
// receipt model. Display only: every value is printed as given, and a sheet that cannot be printed
// whole is refused. validateReceipt in the renderer checks lengths, counts and control characters.
import { LIMITS } from './receipt-render.mjs';

const MAX_LINES = 100;
const MAX_NOTES = 5; // the renderer allows 6 per line; the unit price takes one
const NOTE_CHARS = 150;

function fail(message) {
  throw new TypeError('sheet: ' + message);
}

/** A free-text note as printable parts, split between words. Nothing is cut. */
function noteParts(notes, where, max) {
  if (notes === undefined || notes === null || notes === '') return [];
  if (typeof notes !== 'string') fail(where + ' must be text');
  const parts = [];
  for (let word of notes.split(/\s+/).filter(Boolean)) {
    const last = parts.length - 1;
    if (last >= 0 && parts[last].length + 1 + word.length <= NOTE_CHARS) { parts[last] += ' ' + word; continue; }
    for (; word.length > NOTE_CHARS; word = word.slice(NOTE_CHARS)) parts.push(word.slice(0, NOTE_CHARS));
    if (word) parts.push(word);
  }
  if (parts.length > max) fail(where + ' is too long to print whole');
  return parts;
}

function pairs(rows, where) {
  if (!Array.isArray(rows)) fail(where + ' must be an array');
  return rows.map(row => {
    if (!Array.isArray(row) || row.length !== 2) fail(where + ' must hold label and value pairs');
    return { label: row[0] || 'الرقم', value: row[1] };
  });
}

/** { heading, before, lines, after, foot? } -> renderer model. Lines carry both prices or neither; foot is one text or a list. */
export function sheetModel(sheet) {
  if (!sheet || typeof sheet !== 'object') fail('must be an object');
  if (!Array.isArray(sheet.lines) || sheet.lines.length > MAX_LINES) fail('lines must have at most ' + MAX_LINES + ' entries');
  if (!sheet.lines.length && !sheet.after?.length) fail('has nothing to print');
  return {
    title: 'فريش فرايز | Fresh Fries',
    subtitle: sheet.heading,
    meta: pairs(sheet.before, 'before'),
    lines: sheet.lines.map((line, i) => {
      if (!line || !Number.isSafeInteger(line.quantity) || line.quantity < 1) fail('line ' + i + ' has an invalid quantity');
      if ((line.unit_price === undefined) !== (line.line_total === undefined)) fail('line ' + i + ' needs both prices or neither');
      const priced = line.unit_price !== undefined;
      return { name: line.name, quantity: String(line.quantity), amount: priced ? line.line_total : '—', notes: [...(priced ? ['سعر الوحدة: ' + line.unit_price] : []), ...noteParts(line.notes, 'line ' + i + ' note', MAX_NOTES)] };
    }),
    totals: pairs(sheet.after, 'after').map((row, i) => ({ ...row, ...(i === 0 ? { strong: true } : {}) })),
    footer: [sheet.foot ?? []].flat().flatMap(line => noteParts(line, 'closing line', LIMITS.footer)),
  };
}
