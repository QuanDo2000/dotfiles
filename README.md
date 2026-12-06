# dotfiles

Personal machine setup and configuration for Linux, macOS, and Windows.

## Install

### Linux and macOS

Review [`bootstrap.sh`](scripts/bootstrap.sh), then paste this into Bash or Zsh as your normal user. It uses `curl` or `wget`; if neither is available on Debian/Ubuntu or Arch, it installs `curl` with `sudo` first.

```bash
( set -e; if ! command -v curl >/dev/null && ! command -v wget >/dev/null && [ "$(uname -s)" = Linux ] && command -v sudo >/dev/null; then if command -v apt-get >/dev/null; then sudo apt-get update; sudo apt-get install -y curl; elif command -v pacman >/dev/null; then sudo pacman -S --needed curl; fi; fi; tmp=$(mktemp); trap 'rm -f -- "$tmp"' EXIT; url=https://raw.githubusercontent.com/QuanDo2000/dotfiles/main/scripts/bootstrap.sh; if command -v curl >/dev/null; then curl -fsS --proto '=https' -o "$tmp" "$url"; elif command -v wget >/dev/null; then wget --https-only -O "$tmp" "$url"; else echo 'No downloader found. Install curl or wget and retry.' >&2; exit 1; fi; bash "$tmp" )
```

The script installs any remaining prerequisites on Debian/Arch, then clones to `~/dotfiles` and runs setup. On macOS, finish the Command Line Tools prompt if shown, then rerun the command. See [Nix bootstrap requirements](docs/unix.md#nix-and-home-manager-bootstrap) and [Linux Rex authentication](docs/unix.md#rex-on-linux).

### Fresh NixOS

```bash
nix-shell -p git --run 'git clone https://github.com/QuanDo2000/dotfiles.git ~/dotfiles'
```

Review [host settings](config/host.nix) and [hardware settings](config/hardware-configuration.nix) before activating. See the [NixOS preflight build](docs/unix.md#nixos-and-wsl-profiles) to check the configuration first.

```bash
cd ~/dotfiles
bash ./dotfile packages
```

### Windows

Requires PowerShell 5.1+ or 7 and WinGet. Close Anki and Obsidian, review [`bootstrap.ps1`](scripts/bootstrap.ps1), then paste this as your normal user. If your effective execution policy is `Restricted` and no organization policy is set, the command switches to `RemoteSigned` for this PowerShell session only.

```powershell
& { $ErrorActionPreference = 'Stop'; if ((Get-ExecutionPolicy) -eq 'Restricted' -and (Get-ExecutionPolicy -Scope MachinePolicy) -eq 'Undefined' -and (Get-ExecutionPolicy -Scope UserPolicy) -eq 'Undefined') { Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned -Force }; $tmp = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('dotfiles-' + [guid]::NewGuid())); try { $script = Join-Path $tmp.FullName 'bootstrap.ps1'; Invoke-WebRequest -UseBasicParsing -MaximumRedirection 0 -Uri 'https://raw.githubusercontent.com/QuanDo2000/dotfiles/main/scripts/bootstrap.ps1' -OutFile $script; & $script; if ($LASTEXITCODE -ne 0) { throw "Bootstrap failed (exit code $LASTEXITCODE)." } } finally { Remove-Item -LiteralPath $tmp.FullName -Recurse -Force } }
```

The script installs Git if missing, then clones to `$HOME\Documents\Projects\dotfiles` and runs setup. Windows may prompt for elevation.

#### If PowerShell says script execution is disabled

Run this in the same PowerShell window, then retry the install one-liner:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned
```

No admin rights are needed. The change lasts only until you close that window.

If PowerShell then says `bootstrap.ps1` is not digitally signed, [download the script](https://raw.githubusercontent.com/QuanDo2000/dotfiles/main/scripts/bootstrap.ps1) to Downloads and review it. Then unblock and run just that file:

```powershell
Unblock-File -LiteralPath "$HOME\Downloads\bootstrap.ps1"
& "$HOME\Downloads\bootstrap.ps1"
```

If the policy change has no effect, run `Get-ExecutionPolicy -List`. If `MachinePolicy` or `UserPolicy` is set, follow your organization's script-signing rules or ask IT. See [Windows setup](docs/windows.md) for more details.

## Common commands

Already cloned? Run `./dotfile` on Unix or `.\dotfile.ps1` on Windows from the checkout. Use `--help` or `-Help` for options. Set `DOTFILES_DIR` to use a different path.

| Command | Purpose |
| --- | --- |
| `all` (default) | Run full setup |
| `packages` | Install managed packages and apply platform configuration |
| `update` / `update ai` | Apply managed updates, or update only AI tools and config |
| `doctor` | Check the installation |

Preview with `-d` on Unix or `-Dry` on Windows. Unix updates can [publish validated pin changes](docs/maintenance.md#managed-updates-and-publishing).

Run `./dotfile check --quick` for Unix smoke tests or `./scripts/check.sh` for the full gate.

## More details

- [Unix profiles, bootstrap, and Arch server activation](docs/unix.md)
- [Windows setup, Anki add-ons, and Obsidian vaults](docs/windows.md)
- [Rex terminal and remote access](config/rex/README.md)
- [AI tools, shared skills, and Pi login](docs/ai.md)
- [Update workflow, troubleshooting, and tests](docs/maintenance.md)
