// D3: talk to the cashier Android shell's receipt-printer bridge (android/, protocol v1).
// The shell injects `FF360NativePrinter` only into main-frame pages of https://freshfriesz.com.
// In a normal browser the bridge is absent and nothing here does anything.
// Only ESC/POS raster jobs from escpos-raster.mjs are accepted by the shell.

const ID = /^[A-Za-z0-9_-]{1,64}$/;
const ADDRESS = /^[0-9A-F]{2}(:[0-9A-F]{2}){5}$/;
const MAX_JOB_BYTES = 2 + 20000 * 8 + 72 * 20000 + 3 + 4; // same bound as RasterJob.MAX_BYTES

function fail(message) {
  throw new TypeError('native printer: ' + message);
}

/** The injected bridge object, or null. `scope` defaults to globalThis (tests pass a fake). */
export function nativePrinterBridge(scope = globalThis) {
  const b = scope?.FF360NativePrinter;
  return b && typeof b.postMessage === 'function' && typeof b.addEventListener === 'function' ? b : null;
}

export function toBase64(bytes) {
  if (!(bytes instanceof Uint8Array)) fail('job must be a Uint8Array');
  let bin = '';
  for (let i = 0; i < bytes.length; i += 8192) bin += String.fromCharCode(...bytes.subarray(i, i + 8192));
  return btoa(bin);
}

/**
 * A small client: one outstanding request per id, replies matched by id, a timeout per call.
 * `newId` and `timeoutMs` are injectable for tests.
 */
export function createNativePrinter({ bridge = nativePrinterBridge(), timeoutMs = 30000, newId } = {}) {
  if (!bridge) return null;
  const pending = new Map();
  let counter = 0;
  const makeId = newId || (() => 'r' + Date.now().toString(36) + '-' + (++counter));
  bridge.addEventListener('message', event => {
    let reply;
    try { reply = JSON.parse(typeof event?.data === 'string' ? event.data : ''); } catch { return; }
    if (!reply || reply.v !== 1 || typeof reply.id !== 'string' || !pending.has(reply.id)) return;
    const { resolve, reject, timer } = pending.get(reply.id);
    pending.delete(reply.id);
    clearTimeout(timer);
    if (reply.ok === true) resolve(reply);
    else reject(Object.assign(new Error('printer: ' + (typeof reply.error === 'string' ? reply.error : 'unknown')), { code: typeof reply.error === 'string' ? reply.error : 'unknown' }));
  });
  const call = body => new Promise((resolve, reject) => {
    const id = makeId();
    if (!ID.test(id) || pending.has(id)) { reject(new TypeError('native printer: bad request id')); return; }
    const timer = setTimeout(() => { pending.delete(id); reject(Object.assign(new Error('printer: timeout'), { code: 'timeout' })); }, timeoutMs);
    pending.set(id, { resolve, reject, timer });
    bridge.postMessage(JSON.stringify({ v: 1, id, ...body }));
  });
  return {
    /** Paired Bluetooth devices: [{ name, address }]. Pairing happens in Android settings. */
    async list() {
      const r = await call({ op: 'list' });
      if (!Array.isArray(r.printers)) fail('bad list reply');
      return r.printers.filter(p => p && typeof p.name === 'string' && typeof p.address === 'string' && ADDRESS.test(p.address)).map(p => ({ name: p.name, address: p.address }));
    },
    /** Send one job from buildReceiptJob to a paired printer. Resolves with the bytes written. */
    async print(address, job) {
      if (typeof address !== 'string' || !ADDRESS.test(address)) fail('address must be a paired device address');
      if (!(job instanceof Uint8Array) || job.length < 2 || job[0] !== 0x1b || job[1] !== 0x40 || job.length > MAX_JOB_BYTES) fail('job must come from buildReceiptJob');
      const r = await call({ op: 'print', address, job: toBase64(job) });
      if (r.printed !== job.length) fail('printer reported a different length');
      return r.printed;
    },
  };
}
