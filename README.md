# dotfiles

Personal machine setup and configuration for Linux, macOS, and Windows.

## Install

### Linux and macOS

Download and review [`bootstrap.sh`](scripts/bootstrap.sh), then run it as your normal user:

```bash
bash ~/Downloads/bootstrap.sh
```

The script installs missing Git and download tools on Debian/Arch (requires `sudo`), then clones to `~/dotfiles` and runs setup. On macOS, finish the Command Line Tools prompt if shown, then rerun the script. See [Nix bootstrap requirements](docs/unix.md#nix-and-home-manager-bootstrap) and [Linux Rex authentication](docs/unix.md#rex-on-linux).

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

Requires PowerShell 5.1+ or 7 and WinGet. Close Anki and Obsidian, then download and review [`bootstrap.ps1`](scripts/bootstrap.ps1). Run it as your normal user:

```powershell
& "$HOME\Downloads\bootstrap.ps1"
```

The script installs Git if missing, then clones to `$HOME\Documents\Projects\dotfiles` and runs setup. Windows may prompt for elevation. See [Windows setup](docs/windows.md) if PowerShell blocks the download.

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
