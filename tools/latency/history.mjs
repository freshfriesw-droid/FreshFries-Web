// Run records kept in this browser only, and the text report copied by the user.
// Pure functions so malformed local history and report wording are covered by node --test.

export const STORAGE_NAME = 'ff360-latency-runs-v2';
export const MAX_RUNS = 20;

export const MEASUREMENT_NOTE = 'نوع القياس: زمن وصول المتصفح إلى الخادم بطلب مبهم (no-cors). لا يثبت نجاح HTTP ولا صحة قاعدة البيانات أو المصادقة، ولا يقيس فقد الحزم؛ «تعذر الوصول» يعني فشل الطلب أو تجاوزه المهلة.';
export const FIELD_ACCEPTANCE_NOTE = 'القبول الميداني: غير منجز بهذا القياس وحده؛ يتطلب تكرار القياس من الفروع الثلاثة في فترتي الذروة ومراجعة النتائج.';

const isNum = (v) => v === null || (typeof v === 'number' && Number.isFinite(v));
const isText = (v, max = 120) => typeof v === 'string' && v.length <= max;

function validSummary(s) {
  return s && typeof s === 'object'
    && ['median', 'p95', 'jitter', 'failPct'].every((k) => isNum(s[k]))
    && Number.isInteger(s.sent) && Number.isInteger(s.ok) && s.ok >= 0 && s.ok <= s.sent;
}

export function validRun(r) {
  return r && typeof r === 'object' && !Array.isArray(r)
    && isText(r.at, 40) && !Number.isNaN(Date.parse(r.at))
    && isText(r.branchLabel) && isText(r.networkLabel) && isText(r.periodLabel)
    && typeof r.complete === 'boolean'
    && Array.isArray(r.results) && r.results.length > 0 && r.results.length <= 50
    && r.results.every((x) => x && isText(x.id, 40) && isText(x.label, 200) && validSummary(x.summary));
}

// Accepts whatever is stored (string, null, corrupted JSON) and returns only valid runs.
export function parseRuns(raw) {
  if (typeof raw !== 'string' || !raw) return [];
  let data;
  try { data = JSON.parse(raw); } catch { return []; }
  return Array.isArray(data) ? data.filter(validRun).slice(0, MAX_RUNS) : [];
}

export function addRun(raw, run) {
  if (!validRun(run)) throw new TypeError('invalid run');
  return JSON.stringify([run, ...parseRuns(raw)].slice(0, MAX_RUNS));
}

const fmt = (v) => (v === null || v === undefined ? '—' : String(v));

export function formatReport(run) {
  const lines = [
    'FF360 — قياس زمن الوصول من شبكة الفرع',
    `الوقت: ${run.at}`,
    `الفرع: ${run.branchLabel} | الشبكة: ${run.networkLabel} | الفترة: ${run.periodLabel}`,
    `حالة القياس: ${run.complete ? 'مكتمل لكل الأهداف' : `جزئي (${run.results.length} هدفًا فقط؛ أُوقف قبل الاكتمال)`}`,
    `نوع الاتصال حسب المتصفح: ${run.effectiveType || 'غير متاح'}`,
    `لكل هدف: ${run.count} طلبًا بعد ${run.warmup} للتهيئة، مهلة ${run.timeoutMs} ملي ثانية`,
    MEASUREMENT_NOTE,
    FIELD_ACCEPTANCE_NOTE,
    'الهدف | الوسيط (ملي ثانية) | P95 | التذبذب | تعذر الوصول',
  ];
  for (const r of run.results) {
    const s = r.summary;
    lines.push(`${r.label} | ${fmt(s.median)} | ${fmt(s.p95)} | ${fmt(s.jitter)} | ${fmt(s.failPct)}%`);
  }
  return lines.join('\n');
}
