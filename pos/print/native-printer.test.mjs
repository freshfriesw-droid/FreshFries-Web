import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createNativePrinter, nativePrinterBridge, printWaitMs, toBase64 } from './native-printer.mjs';
import { encodeRasterJob } from './escpos-raster.mjs';

// Fake of the object the Android shell injects (postMessage + message events), answering like MainActivity.
function fakeBridge(answer) {
  const listeners = [];
  const sent = [];
  return {
    sent,
    postMessage(text) {
      sent.push(JSON.parse(text));
      const reply = answer(JSON.parse(text));
      if (reply !== undefined) queueMicrotask(() => listeners.forEach(l => l({ data: typeof reply === 'string' ? reply : JSON.stringify(reply) })));
    },
    addEventListener(type, l) { if (type === 'message') listeners.push(l); },
  };
}
const job = encodeRasterJob({ width: 8, height: 8, bits: new Uint8Array(64).fill(1) }, { paper: 58 });
const ADDR = '00:11:22:AA:BB:CC';

test('absent bridge means no client (plain browser)', () => {
  assert.equal(nativePrinterBridge({}), null);
  assert.equal(nativePrinterBridge({ FF360NativePrinter: { postMessage() {} } }), null);
  assert.equal(createNativePrinter({ bridge: null }), null);
});

test('list and print follow protocol v1 and match replies by id', async () => {
  const b = fakeBridge(m => m.op === 'list'
    ? { v: 1, id: m.id, ok: true, printers: [{ name: 'RPP300', address: ADDR }, { name: 'bad', address: 'x' }] }
    : { v: 1, id: m.id, ok: true, printed: Buffer.from(m.job, 'base64').length });
  const p = createNativePrinter({ bridge: b });
  assert.deepEqual(await p.list(), [{ name: 'RPP300', address: ADDR }]);
  assert.equal(await p.print(ADDR, job), job.length);
  assert.deepEqual(Object.keys(b.sent[0]).sort(), ['id', 'op', 'v']);
  assert.deepEqual(Object.keys(b.sent[1]).sort(), ['address', 'id', 'job', 'op', 'v']);
  assert.deepEqual(new Uint8Array(Buffer.from(b.sent[1].job, 'base64')), job);
  assert.notEqual(b.sent[0].id, b.sent[1].id);
});

test('errors, foreign replies and timeouts reject; nothing else resolves a call', async () => {
  const b = fakeBridge(m => ({ v: 1, id: m.id, ok: false, error: 'not_paired' }));
  await assert.rejects(createNativePrinter({ bridge: b }).print(ADDR, job), e => e.code === 'not_paired');
  for (const wrong of [() => ({ v: 1, id: 'other', ok: true, printers: [] }), () => 'not json', m => ({ v: 2, id: m.id, ok: true, printers: [] })]) {
    await assert.rejects(createNativePrinter({ bridge: fakeBridge(wrong), timeoutMs: 30 }).list(), e => e.code === 'timeout');
  }
  const short = fakeBridge(m => ({ v: 1, id: m.id, ok: true, printed: 3 }));
  await assert.rejects(createNativePrinter({ bridge: short }).print(ADDR, job), /different length/);
});

test('a print waits as long as the slow sending takes; reading the devices does not', async t => {
  const java = readFileSync(new URL('../../android/app/src/main/java/com/freshfriesz/ff360/cashier/BluetoothPrinter.java', import.meta.url), 'utf8');
  const value = name => Number(java.match(new RegExp('static final int ' + name + ' = (\\d+);'))[1]);
  for (const bytes of [300, 43000, 205000, 2 + 20000 * 8 + 72 * 20000 + 7]) {
    // What the shell needs: 24-row bands add headers, every chunk is followed by a pause rounded up, then the drain.
    const sent = bytes * 1.02 + 16, chunk = value('CHUNK');
    const needed = Math.ceil(sent / chunk) * (Math.ceil(chunk * 1000 / value('BYTES_PER_SECOND')) + 2) + value('DRAIN_MS');
    assert.ok(printWaitMs(bytes) >= needed + 12000, bytes + ': ' + printWaitMs(bytes) + ' < ' + needed + ' + connection');
  }
  t.mock.timers.enable({ apis: ['setTimeout'] });
  let state = 'waiting';
  const p = createNativePrinter({ bridge: fakeBridge(() => undefined), timeoutMs: 10 });
  const tall = encodeRasterJob({ width: 576, height: 2800, bits: new Uint8Array(576 * 2800) }, { paper: 80 });
  const print = p.print(ADDR, tall).catch(e => { state = e.code; });
  t.mock.timers.tick(printWaitMs(tall.length) - 1);
  await Promise.resolve(); await Promise.resolve();
  assert.equal(state, 'waiting');
  t.mock.timers.tick(1);
  await print;
  assert.equal(state, 'timeout');
  const long = createNativePrinter({ bridge: fakeBridge(() => undefined), timeoutMs: 90000 });
  state = 'waiting';
  const slow = long.print(ADDR, job).catch(e => { state = e.code; });
  t.mock.timers.tick(89999);
  await Promise.resolve(); await Promise.resolve();
  assert.equal(state, 'waiting');
  t.mock.timers.tick(1);
  await slow;
  const list = p.list();
  t.mock.timers.tick(10);
  await assert.rejects(list, e => e.code === 'timeout');
});

test('only addresses and raster jobs are sent', async () => {
  const b = fakeBridge(() => undefined);
  const p = createNativePrinter({ bridge: b, timeoutMs: 10 });
  await assert.rejects(p.print('00:11:22:aa:bb:cc', job), TypeError);
  await assert.rejects(p.print(ADDR, new TextEncoder().encode('hello')), TypeError);
  await assert.rejects(p.print(ADDR, Array.from(job)), TypeError);
  assert.equal(b.sent.length, 0);
  await assert.rejects(createNativePrinter({ bridge: b, newId: () => 'bad id' }).list(), /bad request id/);
});

test('base64 is exact for large jobs', () => {
  const big = new Uint8Array(200000).map((_, i) => i * 7);
  assert.deepEqual(new Uint8Array(Buffer.from(toBase64(big), 'base64')), big);
});

test('page side and shell side agree on the protocol constants', () => {
  const js = readFileSync(new URL('./native-printer.mjs', import.meta.url), 'utf8');
  const java = readFileSync(new URL('../../android/app/src/main/java/com/freshfriesz/ff360/cashier/BridgeRequest.java', import.meta.url), 'utf8');
  const raster = readFileSync(new URL('../../android/app/src/main/java/com/freshfriesz/ff360/cashier/RasterJob.java', import.meta.url), 'utf8');
  const activity = readFileSync(new URL('../../android/app/src/main/java/com/freshfriesz/ff360/cashier/MainActivity.java', import.meta.url), 'utf8');
  assert.ok(java.includes('Pattern.compile("[A-Za-z0-9_-]{1,64}")') && js.includes('/^[A-Za-z0-9_-]{1,64}$/'));
  assert.ok(java.includes('Pattern.compile("[0-9A-F]{2}(:[0-9A-F]{2}){5}")') && js.includes('/^[0-9A-F]{2}(:[0-9A-F]{2}){5}$/'));
  assert.ok(raster.includes('MAX_BYTES = 2 + (MAX_HEIGHT * 8) + 72 * MAX_HEIGHT + 3 + 4') && js.includes('2 + 20000 * 8 + 72 * 20000 + 3 + 4'));
  assert.ok(activity.includes('BRIDGE = "FF360NativePrinter"') && js.includes('FF360NativePrinter'));
  assert.ok(activity.includes('ORIGIN = "https://freshfriesz.com"'));
});
