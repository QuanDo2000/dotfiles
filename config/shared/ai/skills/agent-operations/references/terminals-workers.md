# Terminals and workers

For local and remote terminal work, use one Rex session per task on the intended host and workspace; verify the server and workspace, verify and retain the full session and block IDs, and keep a verified idle shell for sequential commands. Split one-shots and workers at a verified anchor in that window. Track headless completion without focus; use `--keep-open` only for needed evidence.

For remote terminals, use the destination’s existing Rex server via pinned OpenSSH `ssh://` (using the configured host-key pin) or another already-authorized Rex route. Before acting, verify the actual destination host, login account, Rex server instance and workspace.

Use plain authenticated SSH for remote terminal work only after bounded, read-only checks of authorized Rex routes show Rex is unavailable. State the concrete reason and verify the SSH destination and account. For local or persistent terminal work, tmux remains the fallback only when Rex is unavailable; explain why. Before either fallback, check the original backend for existing sessions, processes or command effects; reuse confirmed work there and stop if the outcome is ambiguous or duplication cannot be ruled out. An identity mismatch, hold or denied approval is not a reason to switch routes. SSH as Rex transport, SFTP and SSH diagnosis remain valid.

Preserve the existing backend; never move, restart, duplicate or replay active work or send shell commands to agent input. Use native terminal, delegation, approval and service lifecycles.

For Hermes Pi terminal work and task-terminal closeout, load `multi-agent-orchestration` and its `references/pi-terminal-agent-operations.md`. Verify exact process and resource absence; report blocked full IDs. Idle, detached, age or status alone isn't completion; no age sweeps or Rex restart.

Other runtimes delegate substantial independent lanes only when worthwhile, preferably 1–3 narrow workers on the cheapest capable models in that runtime, asynchronously when supported. Check active and completed runs first; recover the same child or reuse unchanged artifacts. Give exact sources/workspace, exclusions, stop criteria, evidence, scope, persistent-write and nested-output limits; pass only the matching skill, not global inheritance. One writer per worktree; parent synthesizes and verifies. Independent reviewers inspect read-only, not test, lint, build or mutate; implementer validates or delegates exact commands to a separate no-edit worker.
