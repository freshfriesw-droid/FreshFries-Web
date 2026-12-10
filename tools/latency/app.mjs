import { measureTarget } from './stats.mjs';
import { TARGETS } from './targets.mjs';

const COUNT = 30;
const WARMUP = 2;
const TIMEOUT_MS = 5000;
const STORE_KEY = 'ff360.latency.runs.v1';
const MAX_RUNS = 20;

const $ = (id) => document.getElementById(id);
const tbody = $('results').querySelector('tbody');
let stopRequested = false;
let lastRun = null;

const fmt = (v) => (v === null || v === undefined ? '—' : String(v));
const selectedText = (id) => { const s = $(id); return s.options[s.selectedIndex]?.text ?? ''; };

function renderTable(rows) {
  tbody.replaceChildren();
  let group = null;
  for (const t of TARGETS) {
    if (t.group !== group) {
      group = t.group;
      const tr = document.createElement('tr');
      const td = document.createElement('td');
      td.colSpan = 6; td.className = 'group'; td.textContent = group;
      tr.append(td); tbody.append(tr);
    }
    const r = rows[t.id];
    const s = r?.summary;
    const tr = document.createElement('tr');
    tr.dataset.target = t.id;
    const cells = [t.label, fmt(s?.median), fmt(s?.p95), fmt(s?.jitter), s ? `${s.lossPct}%` : '—', r?.progress ?? ''];
    cells.forEach((text, i) => {
      const td = document.createElement('td');
      td.textContent = text;
      if (i === 4 && s && s.lossPct > 0) td.className = 'bad';
      tr.append(td);
    });
    tbody.append(tr);
  }
}

function loadRuns() {
  try { const v = JSON.parse(localStorage.getItem(STORE_KEY) || '[]'); return Array.isArray(v) ? v : []; } catch { return []; }
}

function saveRun(run) {
  const runs = [run, ...loadRuns()].slice(0, MAX_RUNS);
  try { localStorage.setItem(STORE_KEY, JSON.stringify(runs)); } catch { /* storage full or blocked: keep on screen only */ }
}

function renderHistory() {
  const list = $('history');
  list.replaceChildren();
  for (const run of loadRuns()) {
    const li = document.createElement('li');
    const gw = run.results.find((r) => r.id === 'gateway')?.summary;
    li.textContent = `${run.at} — ${run.branchLabel} — ${run.networkLabel} — ${run.periodLabel} — البوابة: وسيط ${fmt(gw?.median)} / P95 ${fmt(gw?.p95)} / فاقد ${fmt(gw?.lossPct)}%`;
    list.append(li);
  }
}

export function formatReport(run) {
  const lines = [
    'FF360 — قياس زمن الاستجابة',
    `الوقت: ${run.at}`,
    `الفرع: ${run.branchLabel} | الشبكة: ${run.networkLabel} | الفترة: ${run.periodLabel}`,
    `نوع الاتصال حسب المتصفح: ${run.effectiveType || 'غير متاح'}`,
    `لكل هدف: ${run.count} طلبًا بعد ${run.warmup} للتهيئة، مهلة ${run.timeoutMs} ملي ثانية`,
    'الهدف | الوسيط | P95 | التذبذب | الفاقد',
  ];
  for (const r of run.results) {
    const s = r.summary;
    lines.push(`${r.label} | ${fmt(s.median)} | ${fmt(s.p95)} | ${fmt(s.jitter)} | ${s.lossPct}%`);
  }
  return lines.join('\n');
}

async function run(event) {
  event.preventDefault();
  if (!$('setup').reportValidity()) return;
  stopRequested = false;
  $('start').disabled = true; $('stop').disabled = false; $('copy').disabled = true;
  const rows = {};
  renderTable(rows);
  const results = [];
  for (const t of TARGETS) {
    if (stopRequested) break;
    $('status').textContent = `جارٍ قياس: ${t.label}`;
    rows[t.id] = { progress: `0/${COUNT}` };
    renderTable(rows);
    const r = await measureTarget(t.url, {
      count: COUNT, warmup: WARMUP, timeoutMs: TIMEOUT_MS,
      onSample: (n) => { rows[t.id].progress = `${n}/${COUNT}`; renderTable(rows); },
    });
    rows[t.id] = { summary: r.summary, progress: 'تم' };
    results.push({ id: t.id, label: t.label, summary: r.summary });
    renderTable(rows);
  }
  $('start').disabled = false; $('stop').disabled = true;
  if (!results.length) { $('status').textContent = 'أُوقف القياس قبل اكتمال أي هدف.'; return; }
  lastRun = {
    at: new Date().toISOString(),
    branch: $('branch').value, branchLabel: selectedText('branch'),
    network: $('network').value, networkLabel: selectedText('network'),
    period: $('period').value, periodLabel: selectedText('period'),
    effectiveType: navigator.connection?.effectiveType ?? null,
    count: COUNT, warmup: WARMUP, timeoutMs: TIMEOUT_MS,
    complete: results.length === TARGETS.length,
    results,
  };
  saveRun(lastRun);
  renderHistory();
  $('copy').disabled = false;
  $('status').textContent = lastRun.complete ? 'اكتمل القياس. انسخ النتيجة وأرسلها.' : 'أُوقف القياس؛ حُفظت الأهداف المكتملة فقط.';
}

async function copyReport() {
  if (!lastRun) return;
  const text = formatReport(lastRun);
  try {
    await navigator.clipboard.writeText(text);
    $('status').textContent = 'نُسخت النتيجة.';
  } catch {
    const area = document.createElement('textarea');
    area.value = text; area.rows = 12; area.style.width = '100%';
    $('copy').after(area); area.select();
    $('status').textContent = 'تعذر النسخ التلقائي؛ حدد النص الظاهر وانسخه يدويًا.';
  }
}

$('setup').addEventListener('submit', run);
$('stop').addEventListener('click', () => { stopRequested = true; $('status').textContent = 'سيتوقف القياس بعد الهدف الحالي.'; });
$('copy').addEventListener('click', copyReport);
$('clear').addEventListener('click', () => { localStorage.removeItem(STORE_KEY); renderHistory(); });
renderTable({});
renderHistory();
