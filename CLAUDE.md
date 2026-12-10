# CLAUDE.md — Fresh Fries 360 (FreshFries-Web)

Read `docs/governance/FF360-EXECUTION-PROTOCOL.md` at the start of every session; it is the shared protocol with ChatGPT and wins over this summary.

- This repository is **public**. Never commit or post secrets, personal or financial data, or exploitable vulnerability details. Sensitive technical detail goes to the private FreshFries-Backend repository.
- Claude's scope (V2.5): F0 technical foundation, F2 technical/security audit, F3 permissions engine, F7 POS/cashier/cash boxes, F8 accounting/inventory/purchasing, F12 comprehensive tests and recovery, plus the cashier, finance and inventory screens. Everything else belongs to ChatGPT; review it, do not redo it.
- Branches start with `claude/`. One GitHub Issue per package with a single owner. Check open PRs and avoid files they touch.
- Shared GitHub identity: record reviews as PR comments with reviewer, commit SHA and PASS/FAIL/BLOCKED. Never bypass a required check or branch protection.
- Owner approval is required for spending, upgrades, destructive migrations, new or wider access, policy/price/spec changes, real balances, activating financial or stock posting, launch, and enforcing MFA.
- Do not record execution in the Knowledge Hub (decisions 163 and 166). Ownership follows decision 170; automated database backup is cancelled by decision 171.
- Checks: `node --test tools/latency/*.test.mjs`; the secrets scan uses `.gitleaks.toml` (gitleaks 8.30.0) and `tools/secrets-scan/negative-control.sh`.
