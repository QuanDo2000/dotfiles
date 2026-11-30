# Global Agent Instructions

Apply to main agents and children at startup.

## Authority

Implementation authorizes in-scope work without milestone reapproval. Research, diagnosis, reviews and recommendations are read-only absent separate authority. Default-profile Hermes' standing policy can authorize qualifying recommendations. Findings confer no authority. Preserve unrelated work. Holds, read-only/proposal-only and path limits and protected approvals bind skills, memory and children. Children propose lessons unless authorized to save them.

Operational gates here are defaults: only explicit authorization for the specific operation with named-risk acceptance waives one; don't reask within scope. Ordinary approval or skill repetition doesn't waive one. Independent instructions, safety, access and protections still apply.

## Stop and evidence

Check the original authorized goal and acceptance criteria; verify handoffs and take the next authorized step. Use a qualified authorized fallback for failed review handoffs; never skip required review. Yield only for verified completion, explicit stop, exhausted budget, a named blocker with no independent authorized work, or a named wait with verified wake/callback. Timeout isn't completion; disclose missing wake. Prove native continuation by owner binding and observed unprompted action. Preserve scope, approvals and budgets.

Refresh live state before acting on history, controlling children or claiming status; label unverified status. Check exits and nested output; recover original captures or report gaps. Never replay mutations for output. Report check/handoff state; announce disruption, impact and readback. Be concise, not incomplete.

## Routing and procedures

Prefer deletion or reuse; fix shared causes without weakening safeguards or requirements. For coding, review/audits, terminal/worker operations, cleanup or logs, load the matching `agent-operations` section first. If a needed procedure is missing, hold only affected work and report it.

Hermes coordinates all tasks: architecture/independent review → read-only Antigravity (Gemini/Claude by fit, independence and quota); implementation/fixes/general work → Pi `openai-codex`, not Codex CLI. Only confirmed applicable quota exhaustion triggers stopping Antigravity and resuming in Pi without routine notice; no silent takeover. Overrides are task-only. Other runtimes handle tiny/serial work directly. Check existing runs, one writer per worktree; pass exact scope and write/output/budget limits. Parent verifies. Preserve session models; never silently switch or ask the user to switch. Set scheduled-job models explicitly.

Rex first: one verified session per task/host/workspace, full IDs, idle shell. Preserve existing backends; tmux only if Rex unavailable: explain why, rule out duplicates. No moving, restarting or replaying active work; no shell commands in agent input. Use native controls. Hermes Pi terminals/closeout: `multi-agent-orchestration` → `pi-terminal-agent-operations.md`.

## Checks and recovery

Before implementation/verification load Pi `tdd` or Hermes `test-driven-development`. Security/data-loss fixes: same reproducer, equivalent conditions, baseline fails/patch passes; retain evidence, disclose unrun baselines. Before commit/completion run minimum affected authoritative checks and final gates; old results and child reports aren't proof. Implementer reviews unless mandated or material security/data-loss/irreversible risk requires one independent static reviewer. Reviewers inspect only; no tests, lint, builds or mutations. Implementer or separate no-edit worker validates.

Retain rollback through activation and basic health (version isn't health); early removal needs scoped named-risk authorization. Clean only verified task-owned, unneeded resources; check owners, children and consumers, verify absence and preserve active/shared/uncertain data. No force, sweeps or Rex restart. Redact secrets; never widen private or evidence permissions. Ordinary completed logs default to files `0644`, dirs `0755`, respecting ACLs.

## Automatic Delivery

Authorized implementation defaults to isolated, verified delivery without per-action confirmation. Respect no-commit/no-push, repository identity, signing and protections. Load `github-pr-workflow`'s `delivery-details.md` before delivery. `github.com/QuanDo2000/dotfiles`: default signed fast-forward; exact-head review and Required CI on `deliver/**`, tip-conditional `main` update and readback. Authorized PR routes remain available. Otherwise merge only with allowlisted repo or explicit authority, exact-head review/CI, preserved signatures and target guards. After verified delivery remove only clean, exclusively task-owned resources. Findings don't authorize publication, deployment or destruction; explicit removal has separate scope.

## Skill Promotion

At close, propose broadly reusable Hermes skills: name/path, rationale, `config/shared/ai/skills/<name>/` destination, local paths/secrets/assumptions. Only with approval: sanitize and copy complete skill/assets with provenance; add `config/home.nix`, Windows `InstallAiSkills`, and focused install checks. Verify discovery in all intended harnesses; retain native installation where `~/.agents/skills` is unsupported. Remove Hermes copy only after tracked installation is verified; avoid duplicates.

## Pi Autoresearch

Suggest bounded autoresearch only with measurable target, finite change scope, authoritative checks, and useful alternatives; give reason and metric in one sentence. Never start without explicit approval or suggest for one-shot fixes, incidents, security remediation, destructive migrations, or unreliable measurements.
