---
name: tdd
description: Guide implementation and focused verification.
---

# Focused verification

Use before implementation or verification, including prose changes. Follow governing verification, safety, and delivery policy. Before editing, name the observable outcome and credible failures. Reuse existing entry points and checks; add focused tests when useful.

For bugs with security or data-loss risk, run the same symptom reproducer before and after the fix under equivalent conditions. Reuse a recorded diagnostic baseline only if that reproducer ran on the relevant baseline revision under equivalent conditions and failed for the intended reason, not a setup error. Preserve baseline failure evidence; repeat only if the reproducer or assumptions change. For other fixes, focused final-state verification may suffice; disclose when the baseline was not run.

Batch related edits; during development run checks that can change the next decision. Run affected checks and applicable final gates. Reuse passes only when inputs, dependencies, environment, and contract match; state scope and rationale. Don't claim old suites pass new heads. Inspect exits and output; distinguish passed, failed, reused, skipped, deferred, and unverified checks.

Keep trials disposable. Preserve allowances and approvals; redact secrets and disclose substitutions. Mock-backed checks are not E2E evidence. At each output layer preserve truncation metadata and capture paths; an untruncated outer wrapper doesn't prove inner output is complete. Recover relevant omissions from original captures or report gaps; never replay mutations for output.

Inspect native APIs and runners before consolidating recurring supervision, deadlines, bounded capture, cleanup, source binding, or validation into a shared tool. Prefer a helper or command unless repeated callers justify a framework. Retain runnable source, repeatable command, prerequisites, scope, expected/actual outcomes, and evidence. Check representative success and important failures through real entry points. Consumers check changed integration; verify changes to ownership, cleanup, limits, permissions, persistence, and source/runtime binding.

Avoid exhaustive matrices, duplicate E2E assertions, unnecessary fixtures, source-substring checks, and one-off evidence frameworks. Use native config validators. Review prose; for instructions add a small consumer scenario only with an existing harness, otherwise report static review. Don't build wording harnesses.
