## Coding

Use Power of 10 and TigerStyle as cross-language defaults, not certification or language mandates. Safety/correctness precedes performance, then developer experience. Follow repository conventions; don't reformat unrelated code. Mark deliberate limits `debt:` with ceiling and upgrade trigger.

- Prefer explicit branches, iteration, guards, cohesive functions and minimal mutable state and aliases. Expose orchestration, transitions, ownership, lifetimes and cleanup. Extract helpers for meaningful concepts, complex boundaries or clearer orchestration, not size alone.
- Bound external work, growth, retries, queues, concurrency and service iterations; define failure, backpressure, deadlines, cancellation and shutdown.
- Validate at the owning boundary, pass validated values inward, and revalidate at new trust boundaries and before storage/after load. Don't repeat guaranteed checks. Handle expected failures at runtime; assertions are side-effect-free invariants, not debug-only validation or quotas.
- Check fallible calls and subprocess exits; give context, justify ignores, preserve cleanup, rollback and the initiating failure without leaking secrets or continuing corrupt. Specify relevant types, units, ownership, rounding, lengths, overflow, narrowing and safety-sensitive options.
- Estimate costs before design and measure representative performance before claims. Avoid speculative caching, concurrency, abstractions and dependencies. Change authoritative sources, generate and verify required outputs. Use existing strict compiler/type/lint/format checks; fix new warnings without suppression, check boundaries and recovery, disclose pre-existing findings.
