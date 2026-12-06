# Windows setup and operation

See the [quick start](../README.md#windows) for installation. WinGet installs
packages and the pinned FiraCode Nerd Font; no extra package manager is required.
If WinGet is missing, install or update **App Installer** in the Microsoft Store.

## PowerShell execution policy

If PowerShell says script execution is disabled, check the active policies:

```powershell
Get-ExecutionPolicy -List
```

If `MachinePolicy` or `UserPolicy` isn't `Undefined`, follow your organization's
script-signing rules or ask IT. The installer does not override those policies.

Otherwise, if the effective policy is `Restricted`, run this in the same
PowerShell window, then retry the quick start:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned
```

No admin rights are needed. The change lasts only until you close that window.

If `RemoteSigned` says `bootstrap.ps1` is not digitally signed, [download the
script](https://raw.githubusercontent.com/QuanDo2000/dotfiles/main/scripts/bootstrap.ps1)
to Downloads and review it. Then unblock and run just that file:

```powershell
Unblock-File -LiteralPath "$HOME\Downloads\bootstrap.ps1"
& "$HOME\Downloads\bootstrap.ps1"
```

## Rust toolchain

WinGet installs Rust through `Rustlang.Rustup`. A fresh install selects stable;
a full `dotfile.ps1 update` refreshes stable without changing an existing Rustup
default or project override. `doctor` checks that `rustc`, `cargo`,
`rustfmt`, and Clippy run, not which channel is active. To select stable for
your user explicitly, run `rustup default stable`.
Building native Windows targets also needs the MSVC C++ Build Tools with the
**Desktop development with C++** workload (not provisioned here).
Windows Rust compilation is not verified by `doctor`. Add a native
compile/link smoke test when a Windows Rust project is brought into scope.

## Commands and app updates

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
Use `-Dry` to preview; existing conflicting files may prompt or be backed up.
Notepad++ themes are copied into the user profile rather than linked, so
Notepad++ can upgrade them without changing the checkout. Setup migrates old
managed theme links and preserves existing local theme files.

During `all` and full `update`, the installer refreshes PATH and syncs Neovim
plugins, Mason tools, and Tree-sitter parsers. Parser builds default to the
WinGet-managed WinLibs GCC unless you set `CC`; no Visual Studio developer
shell or terminal restart is required.

### Windows symlink setup

If links need changes and the current shell cannot create symlinks, Dotfiles
asks for elevation once for the whole linking step. Approve as the same Windows
user and answer any file-conflict questions in the new PowerShell window. That
window closes after linking; the rest of setup continues in the original shell.
If you decline, setup stops without changing the managed links. PowerShell 7
with Windows Developer Mode can link without a UAC prompt, where permitted. If
your account cannot approve elevation and Developer Mode is unavailable, ask IT
about symlink permissions rather than approving with a different account.

### Other commands

`dotfile.ps1 rex-lan` is opt-in; see [Rex LAN setup and local access warning](../config/rex/README.md#windows--quanarch-over-lan-ssh).
On Windows, `dotfile.ps1 update ai` pulls reviewed pins and installs AI tools
and shared skills without updating other packages; `dotfile.ps1 doctor` checks
the installation. There is no separate `ai` or `verify` command.

**Rex on Windows:** Dotfiles syncs the desktop beta's appearance and shared Rex
config. For hosts without the desktop beta, eligible testers can opt into the
separate standalone server package via Superlogical’s WinGet source. See the
[Windows Rex setup and limitations](../config/rex/README.md#rex-on-windows).

## Anki add-ons

With Anki closed, setup, `packages`, and full `update` install missing
AnkiConnect (`2055492159`), Pass/Fail 2 (`876946123`), and Zoom 24 (`1923741581`)
from SHA-256-pinned AnkiWeb archives. Dotfiles does not replace existing
add-on code or overwrite incomplete add-on directories. Anki still handles
updates through **Tools > Add-ons > Check for Updates**.

If a pinned archive is unavailable or fails verification, use **Tools > Add-ons
> Get Add-ons** in Anki with the reported ID, then close Anki and rerun dotfiles.
Dotfiles removes its old update lock once on existing managed installs.

Dotfiles enables the required add-ons and syncs the selected settings in
`config/windows/anki-addons.json` under `%APPDATA%\Anki2\addons21`.
`dotfile.ps1 doctor` checks presence and settings without changing anything.
AnkiConnect stays bound to `127.0.0.1:8765` with a localhost-only CORS allowlist.
Local API keys, saved zoom levels, `user_files`, decks, profiles, unrelated
add-ons, and prior backups are left alone.

## Obsidian vault and settings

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
