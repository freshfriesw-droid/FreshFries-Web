# AGENTS.md — Fresh Fries 360 (FreshFries-Web)

Instructions for any coding agent working in this repository (ChatGPT, Claude or another).

1. Read `docs/governance/FF360-EXECUTION-PROTOCOL.md` at the start of every session. It defines who owns each phase and shared component, the package cycle, review rules and the actions that need the general manager's approval.
2. This repository is public: no secrets, personal or financial data, or exploitable vulnerability details in code, commits, Issues or PRs.
3. Branch prefixes: `chatgpt/` for ChatGPT, `claude/` for Claude. Existing `ff360/` branches stay valid until closed.
4. One owner per package (GitHub Issue). Do not take over or duplicate the other agent's package; check open PRs before editing a file they touch.
5. Rebase on the latest `main` and rerun checks before merging. Never bypass a required check or branch protection.
6. Every pull request runs the secrets scan (`.github/workflows/ff360-secrets-scan.yml`, config `.gitleaks.toml`).
