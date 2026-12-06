# Unix setup and operation

Start with the [installation instructions](../README.md#install). Run the
bootstrap as your normal user, not with `sudo`; it elevates package-manager
commands only. If package installation fails because its databases are stale,
update the system normally (`sudo pacman -Syu` on Arch, `omarchy update` on
Omarchy) before retrying.
Run commands from the checkout until Home Manager puts `dotfile` on your PATH.

## Nix and Home Manager bootstrap

Arch, Debian, and Omarchy use the native package manager for bootstrap packages, then the
pinned flake for Home Manager user tools and configuration. Use the first-time
setup command above; `dotfile` defaults to `all`.

Generic Linux and Debian use `${username}@linux`; Arch uses
`${username}@arch-server`; Omarchy uses `${username}@omarchy`. `username`
comes from `config/host.nix`.
`dotfile packages` installs upstream Nix only if no Nix client is found after
loading existing profiles. It uses an existing `home-manager` when available,
and falls back to the pinned `~/dotfiles#home-manager` app for bootstrap.
On x86_64 Linux and Apple Silicon macOS, bootstrap downloads the pinned official
Nix release archive over HTTPS, checks its tracked SHA-256 before extraction
or execution, and runs its installer explicitly in multi-user mode (`--daemon`),
accepting the installation prompts as the previous bootstrap did. It enables
`nix-command flakes` for the following flake bootstrap and adds no floating channel.
macOS must be version 14 or newer. Bootstrap requires `tar` with xz support and
`sha256sum` or `shasum`; it does not migrate
or replace an existing Lix/Nix installation. Other bootstrap platforms fail closed.
`dotfile nix-installer` refreshes both archive hashes in the
[Nix installer pins](../packages/nix-installer-pins.txt) without changing the
version or installing anything. The bootstrap reads those pins without Nix,
Python, or jq. Full dependency updates use the same pin maintenance.
Review hash changes before committing; change the version only as a deliberate,
reviewed release update.

## Omarchy

On an existing Omarchy installation, run `./dotfile packages` from the checkout
as your regular user. Setup selects the Omarchy profile via `/etc/os-release`;
it does not install Omarchy itself. `./dotfile --dry symlinks` previews the
Home Manager target without applying it.

The profile adds shared CLI and AI tooling, a Zsh configuration, and Rex's
personal Linux server. Full setup (`dotfile` or `dotfile packages`) and full
`dotfile update` also enable lingering so Rex survives logout, and set the
account's login shell to `/usr/bin/zsh`. If your shell needs changing, you may
be prompted to authenticate. Log out and back in to use the new default shell.
`dotfile symlinks` and `dotfile update ai` leave account settings unchanged.

Dotfiles manages Ghostty's config (using Omarchy's installed binary), Neovim
and its pinned plugins, Git, lazygit, tmux, Starship, SSH, and Pi settings.
Both Pi's `~/.pi/agent/AGENTS.md` and Omarchy's shared `~/.agents/AGENTS.md`
use the repo's [`config/shared/ai/AGENTS.md`](../config/shared/ai/AGENTS.md).
Edit that tracked file rather than the read-only managed links. On first
takeover, activation backs up the selected native configs and the old
Neovim plugin and Mason directories under
`${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/omarchy-configs.*`. It also
backs up a divergent Neovim lockfile before reseeding it on later activations.
A completion marker records the config and data homes after linking and lock
seeding. If the marker is absent, stale, or the managed Neovim tree is no
longer recognizable, activation refuses ambiguous state before moving files.

For an unmarked or partially linked installation, inspect the five Neovim
links and their targets, the current config and data homes, and existing
`omarchy-configs.*` backups. Establish whether the Omarchy handoff completed
before choosing recovery. If its history is unclear, decide whether to keep the
current tree or begin a fresh takeover after preserving the entire config and
data directories. Do not create a completion marker or remove links merely to
bypass the refusal; seek help if the correct disposition is uncertain.

The backup does not cover an existing custom Pi `codex-status` extension or
`~/.local/bin/dotfile`; Home Manager can replace those paths.
Omarchy's app refresh can replace managed app config links; rerun
`dotfile packages` to restore them.
The shared Git config enables signing; provision `~/.ssh/id_ed25519.pub` and
its matching private key, or set a machine-specific key in `~/.gitconfig.local`.

Omarchy still owns Hyprland, its shell, input methods, and desktop defaults.
The Omarchy profile adds a Fontconfig drop-in that defaults monospace text to
FiraCode Nerd Font. An explicit choice in `~/.config/fontconfig/fonts.conf`
still takes precedence. Restart running apps (including the Omarchy shell) to
pick up a new font default.
Dotfiles does not provision server backups, Google Drive, Obsidian Sync, or Rex's
Tailscale listener. Native upgrades use `omarchy update`, not `pacman -Syu`.

## NixOS and WSL profiles

Per-machine values live in tracked `config/host.nix`; hardware settings live in
tracked `config/hardware-configuration.nix`. Edit those files before the first
rebuild if the username, hostname, timezone, NixOS stateVersion, disks, or CPU
settings differ. Shared NixOS/WSL core settings live in `config/nixos/common.nix`;
hardware, desktop, and WSL-specific settings remain in their platform modules.
The package command performs initial NixOS activation and Home Manager setup.
The NixOS flake target is `#${hostName}` from `config/host.nix`; the current
tracked host uses `#nixos`.

Before the first switch on a fresh NixOS machine, build the configuration to check it without activating. Replace `nixos` if you changed `hostName`.

```bash
sudo nixos-rebuild build --flake ~/dotfiles#nixos
```

## Profile ownership and services

Home Manager profile ownership is explicit. Physical NixOS enables Linux
desktop, personal apps, Obsidian Sync, and Google Drive. NixOS-WSL uses the
separate `${hostName}-wsl` system target with no bootloader, hardware, desktop,
or personal-app configuration; `dotfile packages` selects it automatically.
Arch server enables Obsidian Sync, Google Drive, and storage backup, but no
desktop or personal apps. Generic Linux and macOS profiles keep optional groups
disabled. Linux desktop configuration is profile-gated, not merely OS-gated.

Arch server setup and full updates install the tracked service-state backup from
`config/arch-server/service-state-backup/` into `/usr/local/sbin` and
`/etc/systemd/system`, validate its live preflight, and enable its daily timer.
Generic Linux, Omarchy, NixOS, macOS, and AI-only updates do not install these root-owned
units.

`obsidian-headless` and `obsidian-sync` run on NixOS and Arch server. Obsidian GUI
and tracked GUI settings are personal-only. `dotfile obsidian` bootstraps
login/vault setup and restarts managed service; it reuses an existing configured
vault under `~/Documents` unless `-f` is passed.

Home Manager owns tracked Obsidian settings from `config/shared/obsidian` under
`~/Documents/Sync/.obsidian` on personal NixOS. Plugin bundles, themes,
workspace state, bookmarks, starred files, recent files, and Electron app state
stay out of the repo.

Home Manager generates `~/.zshrc` from `config/unix/.zshrc.base`.

Home Manager owns the `lazy.nvim` bootstrap package, and tracked
`lazy-lock.json` pins raw Neovim plugin state. `dotfile packages` and
`dotfile update` restore the locked plugin set on managed profiles and report
failures after the package operation. On Omarchy, the first activation backs up
the native Neovim configuration and plugin and Mason directories. Activation
seeds the tracked lockfile; `dotfile packages` and full `dotfile update` restore
plugins and tools, while `dotfile symlinks` only switches the configuration.

## Rex and Touch ID on macOS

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
See [Rex setup and migration limits](../config/rex/README.md) for tracked settings,
tmux-style shortcuts, and native agent status tracking.

macOS enables Touch ID for interactive `sudo`, including detached sessions, after
nix-darwin activation. Enroll a fingerprint in System Settings first; password
authentication remains available. To test from a local terminal, run `sudo -k`
(to expire cached sudo credentials), then `sudo -v` and authenticate with Touch ID.

## Rex on Linux

All currently declared Linux profiles install the Rex CLI and a personal
`rex.service` through the upstream Home Manager module: generic Linux/Debian,
Arch server, Omarchy, NixOS, and NixOS-WSL (currently x86-64). Only Arch server enables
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
[Rex remote-access notes](../config/rex/README.md) for Windows ↔ Arch private HTTPS,
Mac GUI SSH, and session-safe listener changes.

Linux Rex is installed from its [public stable Nix release](https://www.superlogical.com/rex/docs/linux/installation#nix-and-nixos).
No package token or `rex-auth` step is needed. Dotfiles leaves `/etc/nix/netrc`
untouched; if desired, remove only the legacy Rex credential from that file
and keep any unrelated entries. The versioned upstream flake URL in `flake.nix`
is pinned by `flake.lock`, and the upstream flake pins the binary archive hash.

After activation:

```bash
rex version
rex server status
systemctl --user status rex
journalctl --user -u rex
```

For persistence across logout, `loginctl enable-linger` is required. Dotfiles
sets it automatically on Omarchy; it is already enabled on the current Arch
server. No running tmux sessions are migrated.

`dotfile update` preserves the reviewed Linux Rex release. To upgrade it,
change the versioned stable URL in `flake.nix`, then run `nix flake update rex-linux`.
A running Rex server keeps its old version until restarted; wait until its
sessions can be closed before restarting `rex.service`.

## Arch server: activate existing pins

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

## Arch update authentication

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

## System upgrades and config activation

`dotfile upgrade` runs `sudo pacman -Syu` on Arch, `omarchy update` on Omarchy,
`sudo apt-get update` plus `sudo apt-get upgrade -y` on Debian, or `brew update`
plus `brew upgrade --greedy` on macOS. NixOS remains declarative; use `dotfile
update` there.
`dotfile symlinks` on Debian, Arch, and Omarchy runs the role-specific Home Manager switch from
this checkout, without pulling or installing native prerequisites. It can also
change user packages and services; preview with `dotfile -d symlinks`. NixOS and
macOS use system-managed activation, so this command refuses those platforms.
