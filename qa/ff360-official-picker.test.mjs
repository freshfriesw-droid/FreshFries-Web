// The picker accepts whatever the central menu holds and refuses what it does not.
// Run: node --test qa/ff360-official-picker.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const base = JSON.parse(readFileSync(new URL('./fixtures/central-menu.json', import.meta.url), 'utf8'));
const cut = (a, b) => { const i = html.indexOf(a), j = html.indexOf(b, i); assert.ok(i > 0 && j > i, a); return html.slice(i, j); };
const convert = Function(cut('const fail=msg=>', '\nconst same=').split('\n').filter(l => /^const (fail|qty|money|own|safeName|textSafe)=/.test(l)).join('\n') + cut('\nfunction offerLine(', '\n// Validate against') + cut('\nfunction convert(', '\n}\n') + '\n}\nreturn convert;')();
const menu = () => { const c = structuredClone(base); c.serverNow = '2026-12-26T10:00:00+03:00'; return c; };
const rowsOf = c => [...Object.entries(c.options).map(([k, o]) => [o.sku, o.name, o.price, k]), ...(c.offerSchedule || []).map(o => [o.sku, o.name, o.price, 'o' + Number(o.sku.slice(7))])]
  .reduce((a, [sku, name, price, k]) => { const r = a.find(x => x.ff360_sku === sku); if (r) r.ff360_options.push(k); else a.push({ id: 'row-' + sku, name, price, active: true, ff360_sku: sku, ff360_options: [k] }); return a; }, []);
const line = (c, id, over = {}) => { const o = c.options[id]; return { id: c.rules[id] ? id + '~1' : id, option_id: id, sku: o.sku, quantity: 1, unit_price: o.price, onion: o.sku.startsWith('FF-BG-') ? c.onionOptions[0] : null, addons: [], ...over }; };
const run = (c, lines, { branch = 'شارع القاهرة', scope = 'order', rows = rowsOf(c) } = {}) =>
  convert({ version: 'V14', branch, lines, total: lines.reduce((s, l) => s + l.quantity * l.unit_price + l.addons.reduce((x, a) => x + a.quantity * a.unit_price, 0), 0) }, c, rows, scope, 'FF360-QA');
const offer = (n, over = {}) => ({ id: 'ofr_FF-OFR-' + n, sku: 'FF-OFR-' + n, name: 'عرض ' + n, price: 2000, startsAt: '2026-12-26T00:00:00+03:00', endsAt: '2026-12-29T01:00:00+03:00', branches: ['شارع القاهرة', 'سام مول'], branchWindows: { 'شارع القاهرة': [{ startsAt: '2026-12-26T09:00:00+03:00', endsAt: '2026-12-27T01:00:00+03:00' }], 'سام مول': [{ startsAt: '2026-12-26T10:30:00+03:00', endsAt: '2026-12-26T22:00:00+03:00' }] }, items: [], ...over });
const offerRow = (o, over = {}) => ({ id: o.id, option_id: o.id, sku: o.sku, quantity: 1, unit_price: o.price, onion: null, addons: [], ...over });

test('every sellable item and every add-on of today\'s menu is accepted', () => {
  const c = menu(); let items = 0, addons = 0;
  for (const [id, o] of Object.entries(c.options)) if (o.available && !o.requiresMeal) { assert.equal(run(c, [line(c, id)]).items[0].ff360_option_id, id); items++; }
  for (const [id, rules] of Object.entries(c.rules)) if (c.options[id].available) for (const r of rules) {
    const sku = c.addonSkus[r.addonId], all = Object.values(c.options).filter(o => o.sku === sku), o = all.find(x => x.linkAddonIds.includes(r.addonId)) || all[0];
    if (!o.available) continue;
    const got = run(c, [line(c, id, { addons: [{ id: r.addonId, sku, quantity: 1, unit_price: o.price }] })]);
    assert.equal(got.items[1].ff360_sku, sku); assert.equal(got.items[1].ff360_addon_id, r.addonId); addons++;
  }
  assert.ok(items >= 20 && addons >= 10, items + ' ' + addons);
});
test('a new meal, burger and add-on need no change here', () => {
  const c = menu(), add = (id, o) => { c.options[id] = { available: true, requiresMeal: false, linkAddonIds: [], ...o }; };
  add('m8', { sku: 'FF-MN-008', name: 'جديد', price: 1800 }); add('b5', { sku: 'FF-BG-005', name: 'تربل', price: 2100 });
  add('a15', { sku: 'FF-ADD-011', name: 'بصل', price: 200, requiresMeal: true, linkAddonIds: ['extra_onion'] }); c.addonSkus.extra_onion = 'FF-ADD-011'; c.rules.m8 = [{ addonId: 'extra_onion', maxPerUnit: 2 }];
  const extra = [{ id: 'extra_onion', sku: 'FF-ADD-011', quantity: 2, unit_price: 200 }];
  assert.equal(run(c, [line(c, 'm8', { addons: extra })]).total, 2200);
  assert.equal(run(c, [line(c, 'b5')], { scope: 'burger' }).items[0].qty, 1);
  assert.throws(() => run(c, [line(c, 'b5', { onion: null })]), /البصل/);
  assert.throws(() => run(c, [line(c, 'm8')], { scope: 'burger' }));
  assert.throws(() => run(c, [line(c, 'm8')], { rows: rowsOf(menu()) }), /غير مربوط/);
});
test('an offer is sold at its branch and hour only', () => {
  const o = offer('002'), c = { ...menu(), offerSchedule: [o] };
  assert.deepEqual(run(c, [offerRow(o, { quantity: 2 }), line(c, 'd1')]).items[0], { id: 'row-FF-OFR-002', name: 'عرض 002', qty: 2, price: 2000, item_notes: '', ff360_option_id: 'o2', ff360_sku: 'FF-OFR-002' });
  const no = (l, opt = {}, cat = c) => assert.throws(() => run(cat, [l], opt), Error);
  no(offerRow(o), { branch: 'سام مول' }); no(offerRow(o), { branch: 'شارع الخمسين' }); no(offerRow(o), { scope: 'burger' });
  for (const at of ['2026-12-26T08:59:59+03:00', '2026-12-27T01:00:00+03:00', '2026-12-29T01:00:00+03:00']) no(offerRow(o), {}, { ...c, serverNow: at });
  no(offerRow(o, { unit_price: 1 })); no(offerRow(o, { sku: 'FF-MN-001' })); no(offerRow(o, { onion: 'بصل عادي' })); no(offerRow(o, { addons: [{}] })); no(offerRow(o, { id: 'x' }));
  no(offerRow(o), { rows: rowsOf(menu()) }); no(offerRow(o), {}, menu()); no(offerRow(o), {}, { ...c, offerSchedule: [o, o] });
  no(offerRow(o), {}, { ...c, offerSchedule: [{ ...o, branchWindows: undefined }] }); no(offerRow(o), {}, { ...c, offerSchedule: [{ ...o, branchWindows: {} }] });
  const whole = offer('003', { branchWindows: null }), w = { ...menu(), offerSchedule: [whole] };
  assert.equal(run(w, [offerRow(whole)], { branch: 'سام مول' }).items[0].ff360_option_id, 'o3'); no(offerRow(whole), { branch: 'شارع الخمسين' }, w);
});
