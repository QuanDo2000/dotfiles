# Updates and verification

## Managed updates and publishing

After provisioning, use `dotfile update` to update managed dependencies. On Unix,
it refreshes every repository-managed pin, runs the full repository gate and
checks the current machine's profile, shows the uncommitted diff, then automatically
approves and activates validated changes. AI-only updates use the same full gate.
Previously validated pending updates can resume under their earlier validation.
After successful activation and local health checks, an update tracking
`QuanDo2000/dotfiles` on GitHub `main` advances automatically to signed staging
and CI, including mixed refreshes, flake changes, and major or minor version
bumps. AI-only mode still refreshes only its scoped inputs.

The updater retains the signed candidate locally and creates
`deliver/deps-<sha>` only if absent. It checks the remote tip and
waits up to about 45 minutes for Tests (about two minutes for initial discovery).
A timeout leaves the candidate pending; rerun the same update after review.
The updater reuses unchanged candidates, verifies retained signatures,
and requires a single successful push run of `test.yml` on that branch and SHA.
All six jobs (platform plan, Linux Bash, Windows quick start, PowerShell, Nix
and Required CI) must pass on the same attempt. Missing, skipped, failed or
ambiguous evidence leaves edits pending. Linux can publish shared pin updates
without a Mac. The Nix job still evaluates the Darwin configuration, but
GitHub Actions does not build or run tests on macOS. Previously staged
candidates keep their original workflow; stage a fresh candidate from `main`
after a workflow change.
Use authenticated Git and `gh` with Actions read access. Configure signing and
trusted verification (managed SSH Ed25519 public keys work without a separate
allowed-signers list). After verification the updater pushes a leased signed
fast-forward to `main` and updates the local checkout. Staging refs are not
removed remotely. Branch rules must still authorize the fast-forward.
If the push is rejected or `main` has advanced, validated edits are left pending
rather than overwriting the remote tip. Other upstreams retain the commit,
rebase, recheck, and push flow.
Existing unpublished commits stop publication.
Windows pulls and activates the published pins instead of installing an
unvalidated latest release; it reports when npm has a newer Pi release awaiting
publication.
Full updates install missing native prerequisites for the detected platform
before activating its configured profile; installed-state detection does not
select dependencies.

Nix and Windows read Pi's version and hashes from the same
[release manifest](../packages/pi-agent-release.json). The pin updater stages it
with the [reviewed shrinkwrap](../packages/pi-agent-npm-shrinkwrap.json) and
rejects a lock for a different version. Obsidian Headless also uses a
[release manifest](../packages/obsidian-headless-release.json) and a reviewed
lockfile. If `doctor` reports an interrupted legacy Pi or Obsidian Headless
update, recover it with the pre-manifest dotfiles revision before retrying;
legacy journals contain a Nix recipe, not a JSON manifest.

The [Pi extension manifest](../packages/pi-extensions-release.json) also pins
Nix's npm dependency hash and the Node version used by Windows CI. Setup
renders managed extension paths from its release ID; pin refreshes no longer
rewrite the shared settings template. The Windows
[FiraCode manifest](../packages/firacode-nerd-font-release.json) holds the font
version, archive URL, and checksum; Unix still uses Nixpkgs for the font.
Linux [WebCord](../packages/webcord-release.json) and
[Anki Zoom](../packages/anki-zoom-release.json) have their own release manifests.
Windows Anki still manages its own add-on updates.

## Optional native macOS checks

On Apple Silicon, run these locally when you want native validation. Neither
command activates a configuration or is required for publication:

```bash
nix build --no-link .#darwinConfigurations.mac.system .#rex .#pi-extensions
nix develop -c nix shell .#ci-portability-tools -c bash ./scripts/check_macos_portability.sh
```

## Update logs and timeouts

Unix `dotfile update` and `dotfile update ai` print a private transcript path under
`${XDG_STATE_HOME:-$HOME/.local/state}/dotfile/logs/`. Each non-dry run records
start/end timestamps, its exit status, and native tool output across re-execution.
Dotfile status colors remain enabled on terminals (respecting `NO_COLOR` and
`TERM=dumb`); saved transcripts have terminal escape sequences removed.
Shell failures include command/location context; failures also print a Nix log
retrieval hint. The initial pinned development shell streams build output (`-L`).
Read a failed build's saved compiler output without rebuilding it with
`nix log /nix/store/<failed-derivation>.drv`, using the `.drv` path in the error.
Transcripts are not automatically deleted; remove old logs as needed and review
them for sensitive tool output before sharing. Dry runs do not create logs.

Pi extension closure prefetch reports progress on stderr. Set
`DOTFILE_PREFETCH_TIMEOUT_SECONDS` to an integer from `1` to `86400` (default
`3600`); this bounds prefetch and pipe drain, not the whole update. Timeout,
output overflow, failure, or cancellation stops the update before activation or
publication. Cleanup targets the owned process group, not shared Nix daemon work;
descendants that escape that group require stronger OS-level containment.

## AI-only updates and system activation

Use `dotfile update ai` to update only AI tools and configs. On Unix this
refreshes Pi release pins, managed AI packages, and Pi extensions with
the same isolated validation, diff display, and automatic approval. On Windows it
activates their published validated pins. On NixOS the full update ends with:

```bash
nix flake update --flake ~/dotfiles
sudo nixos-rebuild switch --flake ~/dotfiles#${hostName}
```

On macOS it uses existing `darwin-rebuild` when available:

```bash
sudo HOME=/var/root darwin-rebuild switch --flake ~/dotfiles#mac
```

If `darwin-rebuild` is not installed yet, it bootstraps through the pinned
`~/dotfiles#darwin-rebuild` app.

## Local verification

For fast local feedback on Unix, run `./dotfile check --quick` (or
`./scripts/check.sh --quick`). It uses the local test tools on PATH to run the
Bash CLI, platform, and utility smoke tests without bootstrapping Nix. It does
not run profile evaluations, recovery integration tests, PowerShell, or lint.

For a specific change, pass test filenames to the existing runners from the repo
root. For example:

```sh
bash tests/bash/runner.sh test_obsidian.sh
pwsh -NoProfile -File tests/powershell/runner.ps1 test_obsidian.ps1
```

Run `./scripts/check.sh` from the repo root before pushing changes. The gate
uses `nix shell .#check-nix` to select upstream Nix from the committed flake lock
for its dev-shell entry and child checks. It does not replace the host's Lix/Nix
profile or daemon. A missing client is realized through the normal Nix store;
selection failure aborts the gate rather than silently changing backends.

## CI coverage

When the Nix job runs, it evaluates the flake and nix-darwin system. Linux
builds its custom Obsidian/Pi packages and runs the Pi runtime tests when
their inputs change, on scheduled runs, or when the comparison is unavailable.
macOS builds the Pi extensions package on scheduled runs. The macOS Rex build,
Windows Pi installation smoke test, and Linux Neovim networked plugin sync
run when their inputs change
against the PR base or `main` on a delivery push. They also run on the schedule
or when no comparison base is available. Windows sets up Node only for the
real Pi installation test, which is scoped to the Windows installer, Pi
extension sources and release pin, and its test inputs. For verified, nonempty diffs restricted to
`README.md` and Markdown under `docs/`, CI checks whitespace, local Markdown
link targets, and the README installer instructions without starting platform
jobs. Windows-only changes (`dotfile.ps1`, `config/windows/`, `tests/powershell/`)
skip macOS and Nix and run only the Git signing and CI contract Bash tests.
Windows changes mixed with Markdown skip only macOS. Mac-only changes (`config/darwin.nix`, `config/mac/`) skip
Windows. Changes confined to `config/arch-server/`, `config/nixos/`, and
`config/nixos-wsl/` skip macOS and Windows but retain Linux Bash and Nix.
Scheduled runs and unverifiable diffs still require all platforms. Release-pin
tests run on Linux every time; the macOS repeat and Windows Neovim integration
run when their inputs change, on the schedule, or when the comparison is unavailable.

## Test runners

Bash tests run in the pinned Nix development shell. Requires Nix.

```bash
nix develop path:. -c bash tests/bash/runner.sh
nix develop path:. -c bash tests/bash/runner.sh test_utils.sh
```

PowerShell tests and Windows integrations require PowerShell, Node.js, and Neovim:

```powershell
./tests/powershell/runner.ps1
./tests/powershell/integration_pi_extensions.ps1
./tests/powershell/integration_neovim.ps1
```
