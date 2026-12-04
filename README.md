# dotfiles

Personal setup scripts and configuration files for new machines.

## Requirements

### Linux / macOS

- `sudo`, `curl`, and `git`

### Windows

- PowerShell 5.1+ (Windows PowerShell) or PowerShell 7 (`pwsh`)
- Must be run from an **Administrator** PowerShell (required to create symlinks).
  The script self-elevates via `Start-Process -Verb RunAs` if needed.
- `git` (install via `winget install Git.Git` first, or use another existing Git installation)
- The script installs `winget` packages and the pinned FiraCode Nerd Font; no extra package manager required.
- Rust is installed through WinGet's `Rustlang.Rustup`. A fresh install selects
  stable; full `dotfile.ps1 update` refreshes stable without changing an existing
  Rustup default or project override. `doctor` checks that `rustc`, `cargo`,
  `rustfmt`, and Clippy run, not which channel is active. To select stable for
  your user explicitly, run `rustup default stable`.
  Building native Windows targets also needs the MSVC C++ Build Tools with the
  **Desktop development with C++** workload (not provisioned here).
  debt: Windows Rust compilation is not verified by `doctor`; add a native
  compile/link smoke test when a Windows Rust project is brought into scope.

### Configuration

- `DOTFILES_DIR` environment variable may be set to override where the repo is
  expected to live. Defaults:
  - Linux/macOS: `$HOME/dotfiles`
  - Windows: the parent of the `dotfile.ps1` script location.

## Usage

### Linux / macOS

First-time setup:

```bash
git clone https://github.com/QuanDo2000/dotfiles.git ~/dotfiles
~/dotfiles/dotfile
```

After Home Manager applies, `dotfile` is available on your PATH.

macOS rebuilds pass the declared signed binary cache to `darwin-rebuild` before
activation, so the first switch can download custom Node outputs (including
build-time headers) before the daemon's permanent cache settings take effect.
The official cache and signature verification remain enabled.

macOS uses [Rex](https://www.superlogical.com/rex/docs/installation) for the
terminal and persistent sessions instead of Ghostty/tmux. Nix installs the signed
Rex preview app and CLI, pinned by `packages/rex-release.json`; `dotfile update`
refreshes that pin from the official preview feed. Sparkle updates are disabled
for the immutable bundle. Linux retains desktop Ghostty, and tmux remains
installed with automatic attach/create of `main` on eligible interactive Linux
shells until a Linux Rex client is available. macOS stays on Rex.

After `dotfile packages`, open `~/Applications/Home Manager Apps/Rex.app`
rather than any older `/Applications` copy. No running app or server is stopped
by activation: switch applications only after saving work and closing old
sessions yourself. Remove the old app separately when it is no longer needed.
Catppuccin is imported and selected once automatically at activation, or in the
next new Rex shell if the app is closed; later GUI theme choices are preserved.
See [Rex setup and migration limits](config/rex/README.md) for tracked settings,
tmux-style shortcuts, and native agent status tracking.

macOS enables Touch ID for interactive `sudo`, including detached sessions, after
nix-darwin activation. Enroll a fingerprint in System Settings first; password
authentication remains available. To test from a local terminal, run `sudo -k`
(to expire cached sudo credentials), then `sudo -v` and authenticate with Touch ID.

### Rex on Linux

All currently declared Linux profiles install the Rex CLI and a personal
`rex.service` through the upstream Home Manager module: generic Linux/Debian,
Arch server, NixOS, and NixOS-WSL (currently x86-64). Only Arch also enables
owner-only built-in Tailscale HTTPS for the Windows GUI; other Linux profiles
stay Unix-socket-only. Mac → Arch still uses native OpenSSH over system Tailscale.
No anonymous listener is enabled. macOS and Linux
share the Rex Ctrl+B keybindings and Catppuccin theme source in `config/rex/`.
Linux shell startup attaches to (or creates) tmux session `main`; bare `tmux`
does the same. macOS and shells already inside Rex do not autostart tmux.
Existing nested/embedded-shell guards and `NO_TMUX=1` opt-out remain supported.
Existing running sessions are not stopped or converted.

**Linux is server/automation-only for now:** upstream has not released its Linux
interactive client, and the CLI has no `attach` command. A new Linux terminal/SSH
connection therefore keeps tmux auto-attach, not a Rex terminal. Revisit this
fallback when the Linux client is released; it does not change network access.
macOS continues to use the Rex app. nix-darwin manages the Mac's CLI-only Tailscale
client and launchd daemon; Tailscale owns its writable MagicDNS resolver files.
Keep system Tailscale connected and add `ssh://quando@100.98.211.17` through
Rex's **Add Remote Host…** on the Mac. CLI host declarations do not currently
populate the GUI. Do not also connect the older Tailscale GUI app. See the
[Rex remote-access notes](config/rex/README.md) for Windows ↔ Arch private HTTPS,
Mac GUI SSH, and session-safe listener changes.

`dotfile` / `dotfile packages` checks for the package credential during Linux setup
and securely prompts when it is missing. Retrieve the token by signing into the
[Rex Linux installation page](https://www.superlogical.com/rex/docs/linux/installation).
To configure it separately, run `dotfile rex-auth`. Input is hidden, validated
with HTTPS, and atomically saved in root-owned `/etc/nix/netrc` (`0600`), outside
Git and the Nix store. Redirects never receive the token. Existing unrelated
credentials are preserved; use `sudoedit /etc/nix/netrc` for token rotation.
If Python is absent, setup builds the pinned Nix Python just for this helper.
This credential flow supports Lix/upstream Nix, not Determinate Nix's separate
credential-merging configuration.

The immutable upstream flake URL in `flake.nix` is the public storage destination
returned by the authenticated package endpoint; `flake.lock` pins its NAR hash.
This avoids requiring user-readable credentials for flake evaluation on Lix or
CI. The binary is likewise fetched from upstream's public, hash-pinned archive.
The macOS app and its existing release updater are unchanged.

After activation:

```bash
rex version
rex server status
systemctl --user status rex
journalctl --user -u rex
```

For persistence across logout, `loginctl enable-linger` is required (already
enabled on the current Arch server). No running tmux sessions are migrated.

**debt:** Linux Rex remains on a reviewed preview rather than following the
channel automatically. Add an authenticated Linux pin updater when routine
channel updates are wanted; resolve the new immutable upstream storage URL and
update only `rex-linux` in `flake.lock`. `dotfile update` preserves this pin.

### Linux with Nix/Home Manager

Arch and Debian use the native package manager for bootstrap packages, then the
pinned flake for Home Manager user tools and configuration. Use the first-time
setup command above; `dotfile` defaults to `all`.

Generic Linux and Debian use `${username}@linux`; Arch uses
`${username}@arch-server`. `username` comes from `config/host.nix`.
`dotfile packages` installs upstream Nix only if no Nix client is found after
loading existing profiles. It uses an existing `home-manager` when available,
and falls back to the pinned `~/dotfiles#home-manager` app for bootstrap.
On x86_64 Linux and Apple Silicon macOS, bootstrap downloads the official Nix
2.35.3 release archive over HTTPS, checks its tracked SHA-256 before extraction
or execution, and runs its installer explicitly in multi-user mode (`--daemon`),
accepting the installation prompts as the previous bootstrap did. It enables
`nix-command flakes` for the following flake bootstrap and adds no floating channel.
macOS must be version 14 or newer. Bootstrap requires `tar` with xz support and
`sha256sum` or `shasum`; it does not migrate
or replace an existing Lix/Nix installation. Other bootstrap platforms fail closed.
`dotfile nix-installer` refreshes both platform archive hashes for the fixed
`NIX_BOOTSTRAP_VERSION` in `scripts/packages.sh`, without selecting a newer release
or installing anything. Full dependency updates use the same pin maintenance.
Review hash changes before committing; change the version only as a deliberate,
reviewed release update.

#### Activate an existing Arch server setup from Bash

For the Arch-server role only (Obsidian Sync, Google Drive, and storage backup,
not a generic Linux or desktop profile), with native prerequisites, Nix, and the
repo's guarded `home-manager` already installed, run the following after
approval. Adjust the checkout path if needed.

```bash
/usr/bin/bash --noprofile --norc -euo pipefail -c '
  export DOTFILES_DIR="$HOME/dotfiles"
  export DOTFILE_FLAKE_REF="path:$DOTFILES_DIR"
  export DRY=false QUIET=false FORCE=false
  source "$DOTFILES_DIR/scripts/utils.sh"
  source "$DOTFILES_DIR/scripts/platform.sh"
  source "$DOTFILES_DIR/scripts/packages.sh"
  _home_manager_switch arch-server
'
```

Use this standalone native Bash invocation even from zsh: the helpers use a
local `status` variable, which is read-only in zsh. `packages.sh` loads
`host_config.sh`; `host_config_value username` reads `config/host.nix` (falling
back to `nix eval` if needed), not the login username. The current value is
`quando`, so the target is `path:<checkout>#quando@arch-server`.

This activates the existing pins, rather than refreshing pins with `dotfile
update` or bootstrapping packages with `dotfile packages`. The `path:` reference
includes current local checkout content, including uncommitted changes; it does
not guarantee an unchanged package closure. Activation can change packages,
configuration, and user services.

Keep the installed `home-manager` profile guard on PATH and never bypass it or
remove its initialization markers: `config/home.nix` rejects switches away from
`arch-server` when Google Drive or storage initialization markers exist. Stop
and investigate any refusal. A helper preview with `DRY=true` only prints the
target command; it does not exercise the installed profile guard or activation.

### Windows

Run the following in a normal PowerShell session as the user who will use the
Dotfiles. The script requests elevation separately if needed to create symlinks.

```powershell
git clone https://github.com/QuanDo2000/dotfiles.git $HOME\Documents\Projects\dotfiles
& $HOME\Documents\Projects\dotfiles\dotfile.ps1
```

### Unix commands

Run `dotfile --help` for commands and options. Common commands: `dotfile` for
full setup, `dotfile update` (or `dotfile update ai`) for managed updates,
`dotfile packages` to install packages and potentially activate platform
configuration, `dotfile doctor`, and `dotfile check`.
Use `-d` to preview, `-f` to overwrite, and `-q` to quiet routine progress.

Full Arch `dotfile update` checks sudo credential readiness before refreshing
pins and again immediately before profile activation. If credentials are missing
or expired, it prompts through sudo when standard input and standard error are
terminals, then continues automatically. Unattended runs fail without prompting;
run `sudo -v` and rerun the update in the same attended terminal. Failed or
cancelled authentication stops the update; an existing validated pending update
is retained for resume. AI-only, other-platform and dry updates do not
authenticate. This is a conservative credential check, not a grant of permission
for the installer: its final sudo check remains in place, and a long activation
can still outlast the credential cache.

- debt: the readiness probe uses `sudo -n -v`, so an installer-only NOPASSWD rule
  that cannot validate credentials may need an attended update. Upgrade trigger:
  a supported deployment uses that narrower policy; add a safe exact-command
  readiness mechanism rather than widening its sudo rights.

`dotfile upgrade` runs `sudo pacman -Syu` on Arch, `sudo apt-get update` plus
`sudo apt-get upgrade -y` on Debian, or `brew update` plus `brew upgrade --greedy` on
macOS. NixOS remains declarative; use `dotfile update` there.
`dotfile symlinks` on Debian/Arch runs the role-specific Home Manager switch from
this checkout, without pulling or installing native prerequisites. It can also
change user packages and services; preview with `dotfile -d symlinks`. NixOS and
macOS use system-managed activation, so this command refuses those platforms.

### Windows commands

Run `& $HOME\Documents\Projects\dotfiles\dotfile.ps1 -Help` for commands and
options (adjust the path if needed). Common commands: `all`,
`update` (or `update ai`), `packages`, `upgrade`, `symlinks`, and `doctor`.
Use `-Dry` to preview and `-Force` to overwrite without prompting.

Set `NO_COLOR=1` to disable terminal colors. Quiet mode preserves failures and
required prompts; native subprocess output is unchanged.

Windows `all`, `packages`, and full `update` manage Anki and Obsidian through
WinGet. Close both apps before running these commands.
`dotfile.ps1 upgrade` runs `winget upgrade --all`, including installed packages
outside this repository's managed list. It does not pull the repo, refresh pins,
or run config setup. Close Anki and Obsidian before upgrading; use `-Dry` to
preview the command.
`dotfile.ps1 symlinks` links managed configs, seeds writable Notepad++/Neovim
files, and reloads the GPG agent without installing packages or pulling the repo.
`dotfile.ps1 rex-lan` is opt-in; see [Rex LAN setup and local access warning](config/rex/README.md#windows--quanarch-over-lan-ssh).
Use `-Dry` to preview; existing conflicting files may prompt or be backed up.
On Windows, `dotfile.ps1 update ai` pulls reviewed pins and installs AI tools
and shared skills without updating other packages; `dotfile.ps1 doctor` checks
the installation. There is no separate `ai` or `verify` command.

**Rex on Windows:** Dotfiles syncs the desktop beta's appearance and shared Rex
config. For hosts without the desktop beta, eligible testers can opt into the
separate standalone server package via Superlogical’s WinGet source. See the
[Windows Rex setup and limitations](config/rex/README.md#rex-on-windows).

**Anki add-ons on Windows:** Anki installs and updates add-on code. Dotfiles
requires AnkiConnect (`2055492159`), Pass/Fail 2 (`876946123`), and Zoom 24
(`1923741581`). On a new setup, use **Tools > Add-ons > Get Add-ons** in Anki
with the reported IDs, then close Anki and rerun dotfile. Dotfiles does not
install or replace add-on code. It removes its old update lock once on existing
managed installs; use Anki's **Check for Updates** to get newer versions.

Dotfiles enables the required add-ons and syncs the selected settings in
`config/windows/anki-addons.json` under `%APPDATA%\Anki2\addons21`.
`dotfile.ps1 doctor` checks presence and settings without changing anything.
AnkiConnect stays bound to `127.0.0.1:8765` with a localhost-only CORS allowlist.
Local API keys, saved zoom levels, `user_files`, decks, profiles, unrelated
add-ons, and prior backups are left alone.

Obsidian uses its single registered vault. If there are multiple vaults, set
`DOTFILE_OBSIDIAN_VAULT` to the existing vault's absolute path. With no registered
vault, open/create the intended vault in Obsidian once, close the app, then retry.
Dotfile never starts vault synchronization or chooses among multiple vaults.

Only the selected top-level settings and plugin `data.json` files are copied as
writable files. Existing Windows preferences were captured: matching files reuse
`config/shared/obsidian/`, while differences live in `config/windows/obsidian/`.
Notes, workspaces, login credentials, Sync state, and unlisted settings are left
alone. Changed files get a sibling `.backup.<id>` copy. Plugin binaries and themes
remain managed through Obsidian; on a new vault, install the desired plugins and
theme there before using their settings. `update ai` does not touch either app.

Note: Unix dotfiles are managed by Home Manager. `~/.zshrc` is generated from `config/unix/.zshrc.base`.

### Verification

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

### Agent instructions and skills

Dotfiles manages these files independently, only when their sources exist:

| Source in `config/shared/ai/` | Destination under the user's home |
| --- | --- |
| `AGENTS.md` | `.pi/agent/AGENTS.md` |
| `SOUL.md` | `.hermes/SOUL.md` |

Edit the sources in dotfiles. Home Manager links them on Unix and refuses to
overwrite a conflicting local file. On Windows, AI setup and updates copy them
and retain a sibling backup when replacing a different file. An absent source
is skipped; Home Manager retires its own link, while Windows leaves prior
copies in place.

To sync a skill, commit a directory with a `SKILL.md` and any supporting files:

| Source directory | Destination under the user's home |
| --- | --- |
| `config/shared/ai/skills/<name>/` | `.agents/skills/<name>/` |
| `config/shared/ai/hermes/skills/<name>/` | `.hermes/skills/<name>/` |

Dotfiles manages only the named skill directories, not the whole skills root.
Home Manager links each skill and refuses conflicting directories. Windows
copies each skill, saves replacements in `%LOCALAPPDATA%\dotfiles\skill-backups`,
and leaves old copies in place if their source is later removed. A missing
source directory or one with no skills installs nothing. Local skills with
other names, including Rex's separately installed skill, stay untouched.
Chat sessions and credentials remain native.

### Fast mode

Fast mode is configured in Hermes itself. Set `service_tier` under `agent` in
`~/.hermes/config.yaml`:

```yaml
agent:
  service_tier: fast
```

Pi does not inherit this setting when launched from Hermes. Home Manager removes
the old Pi extension link on activation. On Windows, Pi config sync moves the
old extension to a backup outside Pi's extension directory.

### Pi provider login (Mac and Windows)

Full setup (`dotfile all` or `./dotfile.ps1 all`) checks Pi's Codex subscription
and OpenRouter authentication after installation. Already-ready credentials are
left alone. When a login is missing, setup uses plain terminal prompts rather
than opening Pi's full-screen interface. Codex offers its native browser or
headless device-code login; OpenRouter asks for its API key with input hidden.
Complete the browser approval or terminal prompt and setup checks both providers
again automatically. Ctrl+C cancels. Pi's installed native authentication and
locked credential store own the login and persistence; no credentials are copied
between applications or machines, and the standalone development CLI's basic
`auth.json` writer is not used.

To finish authentication independently, run `dotfile pi-auth` on Mac or
`./dotfile.ps1 pi-auth` on Windows. This does not install/update packages or
change model defaults. Noninteractive runs report missing logins and fail rather
than claim authentication succeeded; updates do not start login.
The shared model shortlist contains only Codex subscription and OpenRouter
routes. After updating an existing machine, apply the configuration through the
normal setup flow; an already-running Pi session may need restarting. Resumed
sessions that explicitly selected Vercel need switching to a configured model.
Readiness checks do not send inference requests or prove provider key validity.

Note: Home Manager owns the `lazy.nvim` bootstrap package, and tracked
`lazy-lock.json` pins raw Neovim plugin state. Neovim uses Snacks pickers on all
platforms; `dotfile packages` and `dotfile update` restore the locked plugin set.
Failures are reported after the package operation.

Note: Home Manager profile ownership is explicit. Physical NixOS enables Linux
desktop, personal apps, Obsidian Sync, and Google Drive. NixOS-WSL uses the
separate `${hostName}-wsl` system target with no bootloader, hardware, desktop,
or personal-app configuration; `dotfile packages` selects it automatically.
Arch server enables Obsidian Sync, Google Drive, and storage backup, but no
desktop or personal apps. Generic Linux and macOS profiles keep optional groups
disabled. Linux desktop configuration is profile-gated, not merely OS-gated.

Arch server setup and full updates install the tracked service-state backup from
`config/arch-server/service-state-backup/` into `/usr/local/sbin` and
`/etc/systemd/system`, validate its live preflight, and enable its daily timer.
Generic Linux, NixOS, macOS, and AI-only updates do not install these root-owned
units.

`obsidian-headless` and `obsidian-sync` run on NixOS and Arch server. Obsidian GUI
and tracked GUI settings are personal-only. `dotfile obsidian` bootstraps
login/vault setup and restarts managed service; it reuses an existing configured
vault under `~/Documents` unless `-f` is passed.

Home Manager owns tracked Obsidian settings from `config/shared/obsidian` under
`~/Documents/Sync/.obsidian` on personal NixOS. Plugin bundles, themes,
workspace state, bookmarks, starred files, recent files, and Electron app state
stay out of the repo.

## Provisioning a fresh NixOS machine

On a freshly-installed NixOS box:

```bash
nix-shell -p git --run 'git clone https://github.com/QuanDo2000/dotfiles.git ~/dotfiles && cd ~/dotfiles && bash ./dotfile packages'
```

Per-machine values live in tracked `config/host.nix`; hardware settings live in
tracked `config/hardware-configuration.nix`. Edit those files before the first
rebuild if the username, hostname, timezone, NixOS stateVersion, disks, or CPU
settings differ. Shared NixOS/WSL core settings live in `config/nixos/common.nix`;
hardware, desktop, and WSL-specific settings remain in their platform modules.
The package command performs initial NixOS activation and Home Manager setup.
The NixOS flake target is `#${hostName}` from `config/host.nix`; the current
tracked host uses `#nixos`.

On a brand-new machine, run this once before the first `switch` to confirm the
config evaluates:

```bash
sudo nixos-rebuild build --flake ~/dotfiles#${hostName}
```

After provisioning, use `dotfile update` to update managed dependencies. On Unix,
it refreshes every repository-managed pin, runs the full repository gate and
checks the current machine's profile, shows the uncommitted diff, then automatically
approves and activates validated changes. AI-only updates use the same full gate.
Previously validated pending updates can resume under their earlier validation.
After successful activation and local health checks, an update tracking
`QuanDo2000/dotfiles` on GitHub `main` pushes a signed fast-forward directly
and updates the local checkout. GitHub Actions runs the full test matrix on
`main` after the push; the updater does not wait for it. Use a canonical GitHub
remote, authenticate Git, and configure commit signing before updating. The
GitHub ruleset must permit the updater's direct push without prior status checks.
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

The `dotfile` command itself is installed by Home Manager on NixOS/macOS; use
`./dotfile` from the repo until the first rebuild has switched successfully.

## Testing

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
