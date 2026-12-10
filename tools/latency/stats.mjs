// FF360 latency statistics. Pure functions, no I/O, so they run in the browser and under node --test.
// A sample is the time until the browser settles an opaque (no-cors) request, in milliseconds,
// or null when the request failed or timed out. It shows reachability and response timing from
// the device, not HTTP success, packet loss or database health.

export function successful(samples) {
  return samples.filter((v) => typeof v === 'number' && Number.isFinite(v) && v >= 0);
}

// Nearest-rank percentile on an ascending copy. p in (0, 100].
export function percentile(values, p) {
  if (!values.length) return null;
  if (!(p > 0 && p <= 100)) throw new RangeError('p must be in (0, 100]');
  const sorted = [...values].sort((a, b) => a - b);
  const rank = Math.ceil((p / 100) * sorted.length);
  return sorted[Math.max(0, rank - 1)];
}

export function median(values) {
  if (!values.length) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
}

// Jitter: mean absolute difference between consecutive successful samples, in send order.
export function jitter(values) {
  if (values.length < 2) return null;
  let total = 0;
  for (let i = 1; i < values.length; i += 1) total += Math.abs(values[i] - values[i - 1]);
  return total / (values.length - 1);
}

const round1 = (v) => (v === null ? null : Math.round(v * 10) / 10);

export function summarize(samples) {
  const ok = successful(samples);
  const sent = samples.length;
  const lost = sent - ok.length;
  return {
    sent,
    ok: ok.length,
    lost,
    failPct: sent ? round1((lost / sent) * 100) : null,
    min: ok.length ? round1(Math.min(...ok)) : null,
    median: round1(median(ok)),
    p95: round1(percentile(ok, 95)),
    max: ok.length ? round1(Math.max(...ok)) : null,
    jitter: round1(jitter(ok)),
  };
}

// Measures one target. fetchImpl and now are injectable so tests need no network.
// Warm-up requests open the connection and are not counted.
export async function measureTarget(url, {
  count = 30,
  warmup = 2,
  timeoutMs = 5000,
  fetchImpl = globalThis.fetch,
  now = () => globalThis.performance.now(),
  onSample = () => {},
} = {}) {
  const samples = [];
  for (let i = 0; i < warmup + count; i += 1) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    const sep = url.includes('?') ? '&' : '?';
    const started = now();
    let rtt = null;
    try {
      await fetchImpl(`${url}${sep}ff360_rtt=${Date.now()}_${i}`, {
        mode: 'no-cors',
        cache: 'no-store',
        credentials: 'omit',
        referrerPolicy: 'no-referrer',
        signal: controller.signal,
      });
      rtt = now() - started;
      if (rtt > timeoutMs) rtt = null;
    } catch {
      rtt = null;
    } finally {
      clearTimeout(timer);
    }
    if (i >= warmup) {
      samples.push(rtt);
      onSample(samples.length, rtt);
    }
  }
  return { url, samples, summary: summarize(samples) };
}
