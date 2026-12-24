// FF360 F7 / D3 — the cashier's offline sale after the app was closed and opened again without a network.
//
// Loaded only by offline.html, and only when a cashier prepared this device in the last shift
// (ff360-offline-sale.mjs keeps that record while FF_CONFIG.offline_sale === true). Nothing is ever sent
// from here: sales are kept in the same durable queue, and the signed-in page sends them later.
import { mountOfflineSale, readReady } from './ff360-offline-sale.mjs';
import { thermalPrinter } from './ff360-thermal-print.mjs';

const el = (tag, text, cls) => { const n = document.createElement(tag); if (text !== undefined) n.textContent = text; if (cls) n.className = cls; return n; };

/** Print window of a normal browser; inside the cashier app the paired thermal printer is used instead. */
function browserPrint(sheet, width) {
  document.querySelector('iframe[data-ff360-offline-print]')?.remove();
  const frame = el('iframe'); frame.dataset.ff360OfflinePrint = String(width); frame.setAttribute('aria-hidden', 'true');
  frame.style.cssText = 'position:fixed;left:-10000px;top:0;width:1px;height:1px;border:0'; document.body.append(frame);
  const d = frame.contentDocument, make = (tag, text) => { const n = d.createElement(tag); n.textContent = text; return n; };
  const row = ([label, value]) => make('p', label ? label + ': ' + value : value);
  d.documentElement.lang = 'ar'; d.documentElement.dir = 'rtl'; d.title = sheet.title;
  d.head.append(make('style', '@page{margin:2mm}body{font:9pt Arial,sans-serif;margin:0;width:' + (width - 4) + 'mm;max-width:100%;overflow-wrap:anywhere}h3{text-align:center}'));
  d.body.replaceChildren(make('h3', 'فريش فرايز | Fresh Fries'), make('h3', sheet.heading), ...sheet.before.map(row),
    ...sheet.lines.map(x => make('p', x.quantity + ' × ' + x.name + (x.notes ? ' — ' + x.notes : '') + ' = ' + x.line_total)), ...sheet.after.map(row), make('p', sheet.foot));
  frame.contentWindow.focus(); frame.contentWindow.print();
}

export function startOfflineSale(host, { storage = localStorage, store, scope = globalThis } = {}) {
  const ready = readReady(storage);
  if (!ready) return null;
  const printer = thermalPrinter({ timeoutMs: 90000 }), choose = el('select'), read = el('button', 'قراءة الأجهزة المقترنة', 'outline'), said = el('p', '', 'muted');
  if (printer) {
    let last = ''; try { last = storage.getItem('ff360-thermal-printer') || ''; } catch { /* no saved printer */ }
    const list = async () => {
      read.disabled = true;
      try {
        const found = await printer.list(), none = el('option', 'اختر الطابعة…'); none.value = '';
        choose.replaceChildren(none, ...found.map(p => { const o = el('option', (p.name || 'جهاز دون اسم') + ' — ' + p.address); o.value = p.address; return o; }));
        choose.value = found.some(p => p.address === last) ? last : ''; said.textContent = found.length ? '' : 'لا توجد أجهزة مقترنة.';
      } catch { said.textContent = 'تعذرت قراءة الأجهزة المقترنة. تأكد من تشغيل بلوتوث.'; }
      read.disabled = false;
    };
    choose.id = 'ff360OfflinePrinter'; choose.setAttribute('aria-label', 'الطابعة'); read.type = 'button'; read.onclick = () => void list(); said.setAttribute('role', 'status');
    host.append(choose, read, said); void list();
  }
  const send = async (sheet, width, say) => {
    if (!printer) { browserPrint(sheet, width); say('طُلبت الطباعة من المتصفح. تحقق من خروج الورقة.'); return; }
    if (!choose.value) { say('اختر الطابعة أولًا.'); return; }
    if (!scope.confirm('طباعة ' + sheet.title + ' على ' + choose.selectedOptions[0].textContent + '؟')) { say('أُلغيت الطباعة؛ لم يُرسل شيء.'); return; }
    say('جارٍ الإرسال إلى الطابعة…');
    try { await printer.printSheet(choose.value, { ...sheet, paper: width }); say('أُرسلت. تحقق من خروج الورقة كاملة.'); } catch { say('تعذرت الطباعة أو لم يكتمل إرسالها. تحقق من الطابعة قبل الإعادة.'); }
  };
  return mountOfflineSale(host, {
    context: () => ({ employee: ready.employee, session: ready.session, branch_id: ready.branch_id, branch: ready.branch, desk: ready.desk }),
    post: async () => { throw new TypeError('offline page'); }, read: async () => { throw new TypeError('offline page'); },
    online: () => false, confirm: text => scope.confirm(text),
    slipButtons: (label, make, say) => [80, 58].map(width => {
      const b = el('button', '🖨️ ' + label + ' ' + width + ' ملم', 'outline'); b.type = 'button'; b.dataset.ff360SheetPrint = String(width);
      b.onclick = () => { const sheet = make(); if (sheet) void send(sheet, width, say); }; return b;
    }),
  }, { storage, store, restored: ready });
}
