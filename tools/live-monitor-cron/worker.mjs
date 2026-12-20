// R2 external schedule (#400): a Cloudflare Cron Trigger asks GitHub to run the existing
// read-only live monitor workflow on main. The workflow is the monitor and its failure is the alert.
// No routes, no page, no stored data. The only secret is GH_MONITOR_DISPATCH_TOKEN: a fine-grained
// GitHub token for FreshFries-Web only, Actions read and write. It is never logged or returned.
export const REPO = 'freshfriesw-droid/FreshFries-Web';
export const WORKFLOW = 'ff360-live-monitor.yml';
export const DISPATCH_URL = `https://api.github.com/repos/${REPO}/actions/workflows/${WORKFLOW}/dispatches`;
const TIMEOUT_MS = 15000;

export async function dispatch(env, fetchImpl = fetch) {
  const token = env?.GH_MONITOR_DISPATCH_TOKEN;
  if (typeof token !== 'string' || !/^github_pat_[A-Za-z0-9_]{20,}$/.test(token)) {
    throw new Error('live monitor dispatch: GH_MONITOR_DISPATCH_TOKEN missing or not a fine-grained token');
  }
  let response;
  try {
    response = await fetchImpl(DISPATCH_URL, {
      method: 'POST',
      redirect: 'error',
      signal: AbortSignal.timeout(TIMEOUT_MS),
      headers: {
        Authorization: `Bearer ${token}`,
        Accept: 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'Content-Type': 'application/json',
        'User-Agent': 'ff360-live-monitor-cron',
      },
      body: JSON.stringify({ ref: 'main' }),
    });
  } catch (error) {
    throw new Error(`live monitor dispatch: request failed (${error?.name || 'error'})`);
  }
  // GitHub answers 204 No Content when the run is queued; anything else is a failed invocation.
  if (response.status !== 204) {
    throw new Error(`live monitor dispatch: GitHub answered ${response.status}`);
  }
  return 'dispatched';
}

export default {
  async scheduled(controller, env, ctx) {
    const result = await dispatch(env);
    console.log(`live monitor ${result} for cron ${controller?.cron ?? 'manual'}`);
  },
  async fetch() {
    return new Response('Not found', { status: 404, headers: { 'Cache-Control': 'no-store' } });
  },
};
