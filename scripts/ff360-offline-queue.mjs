// FF360 F7 / audit D3 — durable offline command queue for the cashier.
//
// Purpose: keep sale commands made while the network is down, then send them once,
// in order, without loss or duplication.
//
// Guarantees (tested in qa/ff360-offline-queue.test.mjs):
// - Every command has a unique request_id (UUID) created on the device. Retries and
//   crash recovery always reuse it; the server cores are idempotent on request_id
//   and refuse a changed payload under the same id (SQLSTATE 23505).
// - Numbering is per device: "<device>-<000001>" is a provisional local number for
//   the printed slip, never the official invoice number (the server assigns that).
// - Commands are sent strictly in device order. A command may refer to the server id
//   of an earlier command with {"$ref": "<request_id>"} (e.g. a collection that pays
//   an offline invoice); the reference must be listed in depends_on.
// - Records are never deleted or edited by the queue. A changed sale is a new command.
// - Offline kinds are limited (default: invoice, collection). Refunds, vouchers and
//   anything that needs an approval are refused offline (proposed rule, see
//   docs/f7/offline-conflict-rules.md).
//
// No network, database or UI code lives here: the transport and storage are injected.

export const STATES = Object.freeze({
  PENDING: 'pending',       // waiting to be sent (also after a retryable failure)
  SENDING: 'sending',       // a send is in flight; recovered to pending after a crash
  DONE: 'done',             // the server confirmed it and returned its id
  CONFLICT: 'conflict',     // the server refused it for a business reason: manager review
  REJECTED: 'rejected',     // the server refused the data itself: manager review
  BLOCKED: 'blocked',       // a command it depends on did not complete
  VOID_LOCAL: 'void_local'  // cancelled on the device before it was ever sent
});
const TERMINAL_FAILED = new Set([STATES.CONFLICT, STATES.REJECTED, STATES.BLOCKED, STATES.VOID_LOCAL]);
export const DEFAULT_OFFLINE_KINDS = Object.freeze(['invoice', 'collection']);
export const MAX_PAYLOAD_BYTES = 32 * 1024;
const DEVICE_ID = /^[A-Z0-9][A-Z0-9-]{1,15}$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

const fail = (code, detail) => Object.assign(new Error(detail ? code + ': ' + detail : code), { code });

// Map a transport error to what the queue must do with the command.
// retry: nothing was decided, send the same request_id again later.
// auth: the session must be renewed; keep the command pending and stop.
// conflict / rejected: a person must review it; never resend automatically.
export function classifyError(error) {
  const code = String(error?.code ?? '');
  const status = Number(error?.status);
  if (error?.name === 'AbortError' || error?.name === 'TypeError') return 'retry';
  if (code === '' || code === 'NETWORK' || code === 'TIMEOUT') return 'retry';
  if (code === '40001' || code === '40P01' || code === '57014' || code === '53300') return 'retry';
  if (Number.isInteger(status) && status >= 500) return 'retry';
  if (status === 429) return 'retry';
  if (code === '42501' || code === 'AUTH_REQUIRED' || code === 'PGRST301' || status === 401) return 'auth';
  if (/^22/.test(code) || code === 'P0001' || code === '23502' || code === '23514') return 'rejected';
  return 'conflict'; // includes 23505 (request reused/duplicate) and 55000 (shift or day closed)
}

function cloneJson(value) {
  const text = JSON.stringify(value);
  if (text === undefined) throw fail('INVALID_PAYLOAD', 'not JSON');
  if (new TextEncoder().encode(text).length > MAX_PAYLOAD_BYTES) throw fail('INVALID_PAYLOAD', 'too large');
  const copy = JSON.parse(text);
  if (JSON.stringify(copy) !== text) throw fail('INVALID_PAYLOAD', 'not stable JSON');
  return copy;
}

function collectRefs(value, out = new Set()) {
  if (Array.isArray(value)) { for (const v of value) collectRefs(v, out); return out; }
  if (value && typeof value === 'object') {
    const keys = Object.keys(value);
    if (keys.includes('$ref')) {
      if (keys.length !== 1 || typeof value.$ref !== 'string') throw fail('INVALID_PAYLOAD', 'bad $ref');
      out.add(value.$ref); return out;
    }
    for (const k of keys) collectRefs(value[k], out);
  }
  return out;
}

function resolveRefs(value, serverIdOf) {
  if (Array.isArray(value)) return value.map(v => resolveRefs(v, serverIdOf));
  if (value && typeof value === 'object') {
    if ('$ref' in value) return serverIdOf(value.$ref);
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, resolveRefs(v, serverIdOf)]));
  }
  return value;
}

// A promise-chain mutex for one page. In the browser pass webLock(...) so that two
// tabs on the same device never flush at the same time.
export function localLock() {
  let tail = Promise.resolve();
  return fn => { const run = tail.then(fn, fn); tail = run.then(() => {}, () => {}); return run; };
}
export function webLock(name, locks = globalThis.navigator?.locks) {
  if (!locks?.request) throw fail('LOCKS_UNAVAILABLE');
  return fn => locks.request(name, { mode: 'exclusive' }, () => fn());
}

export function createOfflineQueue({
  store, transport, deviceId,
  kinds = DEFAULT_OFFLINE_KINDS,
  now = () => Date.now(),
  uuid = () => globalThis.crypto.randomUUID(),
  lock = localLock(),
  backoff = attempts => Math.min(60000, 1000 * 2 ** Math.min(attempts, 6))
} = {}) {
  if (!store || typeof store.append !== 'function' || typeof store.update !== 'function' || typeof store.all !== 'function') throw fail('INVALID_STORE');
  if (!transport || typeof transport.send !== 'function') throw fail('INVALID_TRANSPORT');
  if (typeof deviceId !== 'string' || !DEVICE_ID.test(deviceId)) throw fail('INVALID_DEVICE');
  const allowed = new Set(kinds);

  const mine = async () => (await store.all()).filter(r => r.device_id === deviceId).sort((a, b) => a.seq - b.seq);

  async function enqueue({ kind, payload, dependsOn = [] } = {}) {
    if (!allowed.has(kind)) throw fail('OFFLINE_KIND_NOT_ALLOWED', String(kind));
    const body = cloneJson(payload ?? {});
    if (!Array.isArray(dependsOn) || dependsOn.some(id => typeof id !== 'string')) throw fail('INVALID_DEPENDENCY');
    const deps = [...new Set(dependsOn)];
    const refs = collectRefs(body);
    for (const ref of refs) if (!deps.includes(ref)) throw fail('INVALID_DEPENDENCY', 'reference not declared');
    const id = uuid();
    if (typeof id !== 'string' || !UUID.test(id)) throw fail('INVALID_REQUEST_ID');
    return lock(async () => {
      const existing = new Map((await mine()).map(r => [r.id, r]));
      for (const dep of deps) {
        const d = existing.get(dep);
        if (!d) throw fail('INVALID_DEPENDENCY', 'unknown command');
        if (TERMINAL_FAILED.has(d.state)) throw fail('DEPENDENCY_FAILED', d.state);
      }
      if (existing.has(id)) throw fail('INVALID_REQUEST_ID', 'reused');
      return store.append(deviceId, seq => ({
        id, device_id: deviceId, seq, local_no: deviceId + '-' + String(seq).padStart(6, '0'),
        kind, payload: body, depends_on: deps, state: STATES.PENDING,
        attempts: 0, created_at: new Date(now()).toISOString(),
        next_attempt_at: 0, last_error: null, server_id: null, synced_at: null
      }));
    });
  }

  async function flush() {
    return lock(async () => {
      const records = await mine();
      const byId = new Map(records.map(r => [r.id, r]));
      const set = async (r, patch) => { const next = await store.update(r.id, patch); byId.set(r.id, next); return next; };
      // Crash recovery: an interrupted send is retried with the SAME request_id.
      for (const r of records) if (r.state === STATES.SENDING) await set(r, { state: STATES.PENDING, last_error: 'INTERRUPTED' });
      let sent = 0;
      for (const { id } of records) {
        const r = byId.get(id);
        if (r.state !== STATES.PENDING) continue;
        const deps = r.depends_on.map(d => byId.get(d));
        if (deps.some(d => !d || TERMINAL_FAILED.has(d.state))) { await set(r, { state: STATES.BLOCKED, last_error: 'DEPENDENCY_FAILED' }); continue; }
        if (deps.some(d => d.state !== STATES.DONE)) return { status: 'waiting', sent };
        if (r.next_attempt_at > now()) return { status: 'backoff', sent, retry_at: r.next_attempt_at };
        const payload = resolveRefs(r.payload, ref => byId.get(ref).server_id);
        const sending = await set(r, { state: STATES.SENDING, attempts: r.attempts + 1 });
        let result;
        try {
          result = await transport.send({ kind: r.kind, request_id: r.id, device_id: r.device_id, local_no: r.local_no, payload });
        } catch (error) {
          const action = classifyError(error);
          const code = String(error?.code || error?.name || 'NETWORK').slice(0, 40);
          if (action === 'retry') {
            await set(sending, { state: STATES.PENDING, next_attempt_at: now() + backoff(sending.attempts), last_error: code });
            return { status: 'offline', sent };
          }
          if (action === 'auth') {
            await set(sending, { state: STATES.PENDING, last_error: code });
            return { status: 'auth_required', sent };
          }
          await set(sending, { state: action === 'rejected' ? STATES.REJECTED : STATES.CONFLICT, last_error: code });
          continue;
        }
        if (typeof result?.server_id !== 'string' || !result.server_id) {
          // The server answered but not in the agreed shape: do not guess, stop for review.
          await set(sending, { state: STATES.CONFLICT, last_error: 'INVALID_RESPONSE' });
          continue;
        }
        await set(sending, { state: STATES.DONE, server_id: result.server_id, synced_at: new Date(now()).toISOString(), last_error: null, next_attempt_at: 0 });
        sent++;
      }
      return { status: 'idle', sent };
    });
  }

  // Cancel a sale on this device before it was sent. Commands that depend on it are
  // cancelled with it. Once a command was sent (or is being sent) it can only be
  // reversed online, through the approved refund/reversal path.
  async function voidLocal(id, reason) {
    const why = String(reason ?? '').trim();
    if (why.length < 5 || why.length > 300) throw fail('INVALID_REASON');
    return lock(async () => {
      const records = await mine();
      const target = records.find(r => r.id === id);
      if (!target) throw fail('NOT_FOUND');
      if (target.state !== STATES.PENDING || target.attempts > 0) throw fail('NOT_LOCAL', target.state);
      const doomed = new Set([id]);
      for (const r of records) if (r.depends_on.some(d => doomed.has(d))) doomed.add(r.id);
      for (const r of records) {
        if (!doomed.has(r.id) || r.id === id) continue;
        if (r.state !== STATES.PENDING || r.attempts > 0) throw fail('NOT_LOCAL', 'dependent ' + r.state);
      }
      const at = new Date(now()).toISOString();
      for (const r of records) if (doomed.has(r.id)) await store.update(r.id, { state: STATES.VOID_LOCAL, last_error: 'VOID_LOCAL', void_reason: why, voided_at: at });
      return [...doomed];
    });
  }

  async function summary() {
    const counts = Object.fromEntries(Object.values(STATES).map(s => [s, 0]));
    for (const r of await mine()) counts[r.state]++;
    return { device_id: deviceId, ...counts, needs_review: counts.conflict + counts.rejected + counts.blocked };
  }

  return { enqueue, flush, voidLocal, summary, list: mine };
}

// ---- Storage -------------------------------------------------------------------
// store.append(deviceId, build) must allocate the next sequence for the device and
// write build(seq) atomically. store.update(id, patch) returns the updated record.

export function memoryStore() {
  const rows = new Map(), seqs = new Map();
  const copy = v => JSON.parse(JSON.stringify(v));
  return {
    async append(deviceId, build) {
      const seq = (seqs.get(deviceId) || 0) + 1;
      const rec = build(seq);
      if (rows.has(rec.id)) throw fail('INVALID_REQUEST_ID', 'reused');
      seqs.set(deviceId, seq); rows.set(rec.id, copy(rec)); return copy(rec);
    },
    async update(id, patch) {
      if (!rows.has(id)) throw fail('NOT_FOUND');
      const next = { ...rows.get(id), ...copy(patch) }; rows.set(id, next); return copy(next);
    },
    async all() { return [...rows.values()].map(copy); },
    _raw: rows
  };
}

export function indexedDbStore({ name = 'ff360-offline-queue', idb = globalThis.indexedDB } = {}) {
  if (!idb?.open) throw fail('INDEXEDDB_UNAVAILABLE');
  let opening = null;
  const open = () => opening ??= new Promise((resolve, reject) => {
    const req = idb.open(name, 1);
    req.onupgradeneeded = () => {
      const db = req.result;
      db.createObjectStore('meta');
      db.createObjectStore('commands', { keyPath: 'id' }).createIndex('device_seq', ['device_id', 'seq'], { unique: true });
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
    req.onblocked = () => reject(fail('INDEXEDDB_BLOCKED'));
  });
  async function tx(stores, mode, body) {
    const db = await open();
    return new Promise((resolve, reject) => {
      const t = db.transaction(stores, mode, { durability: 'strict' });
      const out = {};
      t.oncomplete = () => resolve(out.value);
      t.onerror = () => reject(t.error);
      t.onabort = () => reject(t.error || out.error || fail('INDEXEDDB_ABORTED'));
      try { body(t, out); } catch (e) { out.error = e; t.abort(); }
    });
  }
  return {
    append(deviceId, build) {
      return tx(['meta', 'commands'], 'readwrite', (t, out) => {
        const meta = t.objectStore('meta'), key = 'seq:' + deviceId, get = meta.get(key);
        get.onsuccess = () => {
          const seq = (get.result || 0) + 1;
          let rec;
          try { rec = build(seq); } catch (e) { out.error = e; t.abort(); return; }
          meta.put(seq, key);
          t.objectStore('commands').add(rec); // add() fails on a reused request_id
          out.value = rec;
        };
      });
    },
    update(id, patch) {
      return tx(['commands'], 'readwrite', (t, out) => {
        const s = t.objectStore('commands'), get = s.get(id);
        get.onsuccess = () => {
          if (!get.result) { out.error = fail('NOT_FOUND'); t.abort(); return; }
          out.value = { ...get.result, ...JSON.parse(JSON.stringify(patch)) };
          s.put(out.value);
        };
      });
    },
    all() {
      return tx(['commands'], 'readonly', (t, out) => {
        const get = t.objectStore('commands').getAll();
        get.onsuccess = () => { out.value = get.result; };
      });
    },
    async close() { if (opening) (await opening).close(); opening = null; }
  };
}
