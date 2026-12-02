---
name: test-driven-development
description: "Guide implementation and focused verification."
version: 1.3.0
author: Hermes Agent (adapted from obra/superpowers)
license: MIT
platforms: [linux, macos, windows]
metadata:
  hermes:
    tags: [testing, tdd, development, quality, red-green-refactor]
    related_skills: [systematic-debugging, subagent-driven-development]
---

# Reusable Execution and Focused Verification

Use before implementation or verification, including prose changes. Favor real flows through actual entry points over test counts or coverage targets.

## Choose the minimum useful checks

- Name the user-visible outcome and credible failures. Choose the smallest authoritative existing check that can catch them; add a focused test if needed, not duplicate E2E assertions or fixtures.
- Assert observable output, durable state, exit status, or a boundary contract against independently derived expectations, not private structure or the presence of edited text.
- Batch related edits. Run affected checks when results will guide the next decision, not the full suite after each edit or handoff.
- Reuse a pass only for the unchanged tested scope when inputs, dependencies, environment, and relevant contract remain unchanged. State that scope and why the result still applies. An earlier suite pass is not a pass on a new head; run required exact-head gates on the final head.

## Bug fixes: risk-based symptom reproduction

For security or data-loss risk, use the same symptom reproducer on baseline and patch under equivalent conditions: baseline fails for the intended reason, patch passes. Reuse a recorded failure only if it meets those conditions on the relevant baseline revision; a setup error is not a baseline. Otherwise run a safe baseline. Preserve unrelated work and failure evidence. If no safe baseline is available, disclose the gap; never manufacture RED or claim retroactive test-first execution.

Fix the shared cause. After refinements, rerun affected checks and applicable final gates; repeat the baseline only if the reproducer or relevant assumptions changed. For other fixes a focused final-state check may suffice; disclose an unrun baseline.

## Safe execution and completion

Before collecting evidence or consolidating runners, consult [Verification evidence and reusable tooling](references/verification-evidence.md).

Use disposable state or an approved test environment. Protect production data, credentials, deployments, paid services, one-shot allowances, and approval boundaries. Disclose substitutions and coverage gaps; mocks are not E2E evidence.

Follow governing verification policy for final checks, gates, and scoped exceptions. At each output layer preserve truncation metadata and capture paths; an untruncated outer wrapper doesn't prove inner output is complete. Recover relevant omissions from original captures or report gaps; never replay mutations for output. Inspect actual exit status and relevant output; child reports alone are not verification. Report passed, failed, reused, skipped, deferred, and unverified checks.

## Reuse execution tools

Before consolidating, building, changing, reusing, or verifying a shared tool or its consumer integration, read [Verification evidence and reusable tooling](references/verification-evidence.md).

Inspect native APIs and runners first. Prefer a helper or command unless repeated callers justify a framework.
