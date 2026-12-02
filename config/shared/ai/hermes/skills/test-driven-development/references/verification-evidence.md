# Verification evidence and reusable tooling

## Safe execution and completion

- Use disposable state or an approved test environment. Production data, credentials, deployments, paid services, one-shot allowances, and explicit approval boundaries remain protected. Exercise real components; disclose unavoidable substitutions and unavailable coverage. Mock-backed checks are not E2E evidence.
- Use existing runner output rather than a separate evidence framework. Redact secrets and private data. A screenshot alone does not prove hidden state or safety properties.
- At completion, follow the governing verification policy for focused checks, applicable repository gates, and scoped exceptions on the final revision. Inspect actual exit status and relevant output; report passed, failed, reused, skipped, deferred, and unverified checks. Child reports alone are not verification.
- At each output layer preserve truncation metadata and capture paths; an untruncated outer wrapper doesn't prove inner output is complete. Recover relevant omissions from original captures or report gaps; never replay mutations for output.

## Reuse execution tools

- Inspect native APIs and runners before consolidating recurring supervision, deadlines, bounded capture, cleanup, source binding, or validation into a shared tool. Prefer a helper or command unless repeated callers justify a framework.
- Retain runnable source, repeatable command, prerequisites, scope, expected/actual outcomes, and evidence. Check representative success and important failures through real entry points. Consumers check changed integration; verify changes to ownership, cleanup, limits, permissions, persistence, and source/runtime binding.
- Avoid exhaustive matrices. Use native config validators. Review prose; for instructions add a small consumer scenario only with an existing harness, otherwise report static review. Don't build wording harnesses.
