// D3/F7: turn one development receipt (ff360_pos_recent_receipts, schema 1, as validated by the
// manager centre) into the renderer's receipt model. Display only: every amount is printed
// exactly as the database wrote it. The cent checks below only compare (they reject an
// inconsistent receipt) and never produce a printed value. Development receipts only; this
// is not a tax invoice, proof of payment or a commercial print path.

export const RECEIPT_TIMEZONE_OFFSET_MINUTES = 180; // Asia/Aden: UTC+3 all year, no daylight saving
export const CHANNELS = Object.freeze({ local: 'محلي', delivery: 'توصيل', reservation: 'حجز' });
export const METHODS = Object.freeze([['cash', 'نقدًا'], ['wallet', 'محفظة إلكترونية'], ['bank', 'بنكي']]);
export const TOTALS = Object.freeze([
  ['items_subtotal', 'إجمالي الأصناف'],
  ['delivery_fee', 'رسوم التوصيل'],
  ['total', 'إجمالي الفاتورة'],
  ['collected', 'التحصيل المسجل'],
  ['refunded', 'المرتجعات المسجلة'],
  ['net_collected', 'صافي التحصيل'],
  ['uncollected_before_refunds', 'غير محصل من أصل الفاتورة قبل المرتجعات'],
]);
const TECHNICAL = /^DEV-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const UNSAFE = /[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/;
const MAX_LINES = 100;
const MAX_NAME = 160;

function fail(message) {
  throw new TypeError('development receipt: ' + message);
}

/** Exact cents of a non-negative decimal string with at most two fraction digits, else null. */
export function exactCents(s) {
  if (typeof s !== 'string' || !/^(?:0|[1-9][0-9]{0,37})(?:\.[0-9]{1,2})?$/.test(s)) return null;
  const [whole, fraction = ''] = s.split('.');
  return BigInt(whole) * 100n + BigInt(fraction.padEnd(2, '0'));
}

function cents(value, where) {
  const c = exactCents(value);
  if (c === null) fail(where + ' is not an exact amount');
  return c;
}

// RFC 3339 with an explicit zone ('Z' or ±HH:MM), as PostgreSQL writes timestamptz to JSON.
// Zone-less text would be read in the device's own time zone, so it is rejected; so are
// impossible calendar dates and times. Date.parse is not used.
const INSTANT = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,6}))?(?:(Z)|([+-])(\d{2}):(\d{2}))$/;

function instant(value, where) {
  const m = typeof value === 'string' ? INSTANT.exec(value) : null;
  if (!m) fail(where + ' is not a timestamp with an explicit time zone');
  const int = x => parseInt(x, 10);
  const [y, mo, d, h, mi, s] = m.slice(1, 7).map(int);
  const fraction = (m[7] || '').padEnd(6, '0');
  const ms = int(fraction.slice(0, 3)), micro = int(fraction.slice(3));
  const local = Date.UTC(y, mo - 1, d, h, mi, s, ms);
  // An impossible field (Feb 30, 24:00, :60) rolls over in Date.UTC, so the round trip differs.
  if (y < 2000 || new Date(local).toISOString().slice(0, 19) !== value.slice(0, 19)) fail(where + ' is not a valid calendar time');
  let at = local;
  if (!m[8]) {
    const oh = int(m[10]), om = int(m[11]);
    if (oh > 14 || om > 59) fail(where + ' has an invalid time zone offset');
    at = local - (m[9] === '-' ? -1 : 1) * (oh * 60 + om) * 60000;
  }
  // `ms` is for display (minutes only); `us` is for ordering: exact BigInt microseconds, since
  // at * 1000 + micro passes 2^53 from year 2255 and the parser accepts years up to 9999.
  return { ms: at, us: BigInt(at) * 1000n + BigInt(micro) };
}

/** 'YYYY-MM-DD HH:MM' in Asia/Aden, independent of the device's time zone and locale. */
export function adenTime(ms) {
  const d = new Date(ms + RECEIPT_TIMEZONE_OFFSET_MINUTES * 60000);
  const p = n => String(n).padStart(2, '0');
  return d.getUTCFullYear() + '-' + p(d.getUTCMonth() + 1) + '-' + p(d.getUTCDate()) + ' ' + p(d.getUTCHours()) + ':' + p(d.getUTCMinutes());
}

/**
 * Build the renderer model for one development receipt.
 * `asOf` is the review's as_of timestamp; `branchName` is the branch's display name (or its code).
 * Throws TypeError, so nothing is printed, when the receipt is incomplete or inconsistent.
 */
export function developmentReceiptModel(r, { asOf, branchName } = {}) {
  if (!r || typeof r !== 'object' || Array.isArray(r)) fail('must be an object');
  if (typeof r.technical_number !== 'string' || !TECHNICAL.test(r.technical_number)) fail('technical number is not a development number');
  if (!Object.prototype.hasOwnProperty.call(CHANNELS, r.channel)) fail('unknown channel');
  if (typeof branchName !== 'string' || !branchName.trim() || branchName.length > MAX_NAME || UNSAFE.test(branchName)) fail('branch name is required');
  const issued = instant(r.issued_at, 'issued_at'), statusAt = instant(asOf, 'asOf');
  if (issued.us > statusAt.us) fail('issued after the review time');
  if (!Array.isArray(r.lines) || r.lines.length < 1 || r.lines.length > MAX_LINES) fail('lines must have 1..' + MAX_LINES + ' entries');

  const t = Object.fromEntries(TOTALS.map(([k]) => [k, cents(r[k], k)]));
  if (t.items_subtotal + t.delivery_fee !== t.total) fail('total does not equal items plus delivery');
  // Implied by the two derived checks below for non-negative amounts; kept as an explicit guard.
  if (t.collected > t.total || t.refunded > t.collected) fail('collection or refund exceeds its limit');
  if (t.net_collected !== t.collected - t.refunded || t.uncollected_before_refunds !== t.total - t.collected) fail('derived totals disagree');

  let subtotal = 0n;
  const lines = r.lines.map((x, i) => {
    if (!x || typeof x.name !== 'string' || !x.name.trim() || x.name.length > MAX_NAME || UNSAFE.test(x.name)) fail('line ' + i + ' has an invalid name');
    if (!Number.isInteger(x.quantity) || x.quantity < 1 || x.quantity > 100) fail('line ' + i + ' has an invalid quantity');
    const unit = cents(x.unit_price, 'line ' + i + ' unit price'), total = cents(x.line_total, 'line ' + i + ' total');
    if (BigInt(x.quantity) * unit !== total) fail('line ' + i + ' total does not equal quantity × unit price');
    subtotal += total;
    return { name: x.name.trim(), quantity: String(x.quantity), amount: x.line_total, notes: ['سعر الوحدة: ' + x.unit_price] };
  });
  if (subtotal !== t.items_subtotal) fail('lines do not add up to the items subtotal');

  if (!r.methods || typeof r.methods !== 'object' || Object.keys(r.methods).length !== METHODS.length) fail('methods must be cash, wallet and bank');
  let paid = 0n, refund = 0n;
  const methodRows = METHODS.map(([m, label]) => {
    const row = r.methods[m];
    if (!row || typeof row !== 'object') fail('method ' + m + ' is missing');
    const p = cents(row.collected, m + ' collected'), f = cents(row.refunded, m + ' refunded');
    if (f > p) fail('method ' + m + ' refund exceeds its collection');
    paid += p;
    refund += f;
    return { label: label + ' — تحصيل / مرتجع', value: row.collected + ' / ' + row.refunded };
  });
  if (paid !== t.collected || refund !== t.refunded) fail('methods do not add up to the collection and refund totals');

  return {
    title: 'فريش فرايز | Fresh Fries',
    subtitle: 'فاتورة مبيعات — نسخة تطويرية غير تجارية',
    meta: [
      { label: 'الفرع', value: branchName.trim() },
      { label: 'رقم تقني', value: r.technical_number },
      { label: 'نوع الطلب', value: CHANNELS[r.channel] },
      { label: 'تاريخ الإصدار', value: adenTime(issued.ms) },
      { label: 'حالة التحصيل حتى', value: adenTime(statusAt.ms) },
      { label: 'العملة', value: 'ريال يمني' },
    ],
    lines,
    totals: [...TOTALS.map(([k, label]) => ({ label, value: r[k], strong: k === 'total' })), ...methodRows],
    footer: [
      'المبلغ غير المحصل قبل المرتجعات ليس ذمة جديدة بعد رد المبلغ.',
      'معاينة من سجلات التطوير؛ ليست إثبات دفع أو فاتورة رسمية.',
    ],
  };
}
