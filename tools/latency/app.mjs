import { measureTarget } from './stats.mjs';
import { TARGETS } from './targets.mjs';
import { STORAGE_NAME, parseRuns, addRun, formatReport } from './history.mjs';

const COUNT = 30;
const WARMUP = 2;
const TIMEOUT_MS = 5000;

const $ = (id) => document.getElementById(id);
const tbody = $('results').querySelector('tbody');
const inputs = ['branch', 'network', 'period'];
let stopRequested = false;
let lastRun = null;

const fmt = (v) => (v === null || v === undefined ? '—' : String(v));
const selectedText = (id) => { const s = $(id); return s.options[s.selectedIndex]?.text ?? ''; };

function readStore() {
  try { return localStorage.getItem(STORAGE_NAME); } catch { return null; }
}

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
    const cells = [t.label, fmt(s?.median), fmt(s?.p95), fmt(s?.jitter), s ? `${s.failPct}%` : '—', r?.progress ?? ''];
    cells.forEach((text, i) => {
      const td = document.createElement('td');
      td.textContent = text;
      if (i === 4 && s && s.failPct > 0) td.className = 'bad';
      tr.append(td);
    });
    tbody.append(tr);
  }
}

function renderHistory() {
  const list = $('history');
  list.replaceChildren();
  for (const run of parseRuns(readStore())) {
    const li = document.createElement('li');
    const gw = run.results.find((r) => r.id === 'gateway')?.summary;
    const state = run.complete ? 'مكتمل' : 'جزئي';
    li.textContent = `${run.at} — ${run.branchLabel} — ${run.networkLabel} — ${run.periodLabel} — ${state} — البوابة: وسيط ${fmt(gw?.median)} / P95 ${fmt(gw?.p95)} / تعذر ${fmt(gw?.failPct)}%`;
    list.append(li);
  }
}

function setRunning(running) {
  $('start').disabled = running;
  $('stop').disabled = !running;
  for (const id of inputs) $(id).disabled = running;
}

async function run(event) {
  event.preventDefault();
  if (!$('setup').reportValidity()) return;
  // Freeze the context now: edits during the run cannot change what the results are attributed to.
  const context = Object.freeze({
    branch: $('branch').value, branchLabel: selectedText('branch'),
    network: $('network').value, networkLabel: selectedText('network'),
    period: $('period').value, periodLabel: selectedText('period'),
    effectiveType: navigator.connection?.effectiveType ?? null,
  });
  stopRequested = false;
  setRunning(true);
  $('copy').disabled = true;
  $('context').textContent = `يقاس الآن: ${context.branchLabel} — ${context.networkLabel} — ${context.periodLabel}`;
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
  setRunning(false);
  if (!results.length) { $('status').textContent = 'أُوقف القياس قبل اكتمال أي هدف.'; return; }
  lastRun = {
    at: new Date().toISOString(), ...context,
    count: COUNT, warmup: WARMUP, timeoutMs: TIMEOUT_MS,
    complete: results.length === TARGETS.length,
    results,
  };
  try { localStorage.setItem(STORAGE_NAME, addRun(readStore(), lastRun)); } catch { /* storage blocked: keep on screen only */ }
  renderHistory();
  $('copy').disabled = false;
  $('status').textContent = lastRun.complete ? 'اكتمل القياس. انسخ النتيجة وأرسلها.' : 'أُوقف القياس؛ النتيجة جزئية وتظهر كذلك في النص المنسوخ.';
}

async function copyReport() {
  if (!lastRun) return;
  const text = formatReport(lastRun);
  try {
    await navigator.clipboard.writeText(text);
    $('status').textContent = 'نُسخت النتيجة.';
  } catch {
    const area = document.createElement('textarea');
    area.value = text; area.rows = 14; area.style.width = '100%';
    $('copy').after(area); area.select();
    $('status').textContent = 'تعذر النسخ التلقائي؛ حدد النص الظاهر وانسخه يدويًا.';
  }
}

$('setup').addEventListener('submit', run);
$('stop').addEventListener('click', () => { stopRequested = true; $('status').textContent = 'سيتوقف القياس بعد الهدف الحالي.'; });
$('copy').addEventListener('click', copyReport);
$('clear').addEventListener('click', () => { try { localStorage.removeItem(STORAGE_NAME); } catch { /* ignore */ } renderHistory(); });
renderTable({});
renderHistory();
