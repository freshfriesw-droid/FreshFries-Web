# R2 live monitor — Cloudflare Cron Trigger (#400)

A separate Worker, `ff360-live-monitor-cron`. At 17 and 41 minutes past every hour (UTC) it asks GitHub to run
`.github/workflows/ff360-live-monitor.yml` on `main`. That workflow is the monitor: production serves exact `main`,
the official domain answers, the Ops and KH projects are healthy, and the KH database answers the public menu read.
A failed run is the alert. This Worker has no routes, no `workers.dev` address, no preview URLs and no assets,
and it does not touch the production Worker `freshfries-web`.

## Owner setup (once)

1. **GitHub token:** create a *fine-grained* personal access token.
   - Resource owner: `freshfriesw-droid`.
   - Repository access: **only** `FreshFries-Web`.
   - Permissions: **Actions: Read and write**. GitHub adds *Metadata: Read* by itself. Grant nothing else.
   - Set an expiry date and note it.
2. **Cloudflare:** Workers & Pages → Create → Import a repository → `FreshFries-Web`.
   - Root directory: `tools/live-monitor-cron`.
   - Production branch: `main`.
   - Build watch path: `tools/live-monitor-cron/*`.
   The name comes from `wrangler.jsonc`.
3. **Store the token:** in that Worker → Settings → Variables and Secrets → add a **Secret** named
   `GH_MONITOR_DISPATCH_TOKEN` and paste the token there, nowhere else.
4. **Check:** after the next :17 or :41, Actions → "FF360 R2 live monitor" shows a `workflow_dispatch` run.

Cron Triggers and these requests stay within the free plans. The token can only start, cancel or re-run workflows
in this one repository. Rotate it before expiry by updating the secret. If GitHub refuses the request (expired or
revoked token), the Worker's invocation fails and Cloudflare's logs record the status code; no token is ever logged.
