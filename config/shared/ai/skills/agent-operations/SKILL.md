---
name: agent-operations
description: Use before operational decisions. Load only needed rules.
license: MIT
metadata:
  author: Quan Do (QuanDo2000), Hermes Agent
---

# Agent operations

Follow startup policy and load the relevant references before the decision or work below. If a required reference cannot load, hold affected work and report it.

Default project-generated logs, test fixtures, reports, and scratch to a dedicated, Git-ignored directory inside the owning project or worktree. Pass the output path explicitly when tools would otherwise write into `$HOME` or directly into `~/Documents`. If the project path is unsuitable (for example, a Unix socket path limit), use an approved private scratch location and report where retained artifacts went. This does not relocate managed app state or authorize moving or deleting existing files.

- Before acting on ambiguous scope, authority, holds or exceptions, or saving lessons as a child: [Authority](references/authority.md).
- Before handling a failed handoff, claiming status or continuation, or yielding: [Stop and evidence](references/stop-evidence.md).
- Before delegating, scheduling or using terminals: [Routing and procedures](references/routing.md).
- Before implementation, verification or recovery: [Checks and recovery](references/checks-recovery.md).
- Before commit, push, merge or cleanup: [Automatic Delivery](references/delivery.md); also load applicable checks and cleanup rules.

Load the matching topic before affected work:

- [Coding](references/coding.md)
- [Reviews, audits and evidence](references/reviews-audits-evidence.md)
- [Terminals and workers](references/terminals-workers.md)
- [Cleanup and logs](references/cleanup-logs.md)
- [Pi followups](references/pi-followups.md): Pi must open before proposing skill promotion or autoresearch, and check at close.

Use `tdd` (Pi) or `test-driven-development` (Hermes) for verification, `requesting-code-review` for Hermes reviews, `github-code-review` for GitHub PRs, and `github-pr-workflow` for delivery.
