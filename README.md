# dotfiles

Personal machine setup and configuration for Linux, macOS, and Windows.

## Install

### Linux and macOS

Paste this as your normal user. It fetches and runs [`bootstrap.sh`](scripts/bootstrap.sh), preferring `curl` and falling back to `wget`. If neither is available on Debian/Ubuntu or Arch, it installs `curl` first.

```bash
(
  set -e
  if ! command -v curl >/dev/null && ! command -v wget >/dev/null; then
    if [ "$(uname -s)" = Linux ] && command -v sudo >/dev/null; then
      if command -v apt-get >/dev/null; then
        sudo apt-get update
        sudo apt-get install -y curl
      elif command -v pacman >/dev/null; then
        sudo pacman -S --needed curl
      fi
    fi
  fi

  tmp=$(mktemp -d)
  trap 'rm -rf -- "$tmp"' EXIT
  url=https://raw.githubusercontent.com/QuanDo2000/dotfiles/main/scripts/bootstrap.sh
  if command -v curl >/dev/null; then
    curl -fsS --proto '=https' "$url" -o "$tmp/bootstrap.sh"
  elif command -v wget >/dev/null; then
    wget --https-only -O "$tmp/bootstrap.sh" "$url"
  else
    printf '%s\n' 'No downloader found. Automatic curl installation requires sudo and apt-get or pacman on Linux.' >&2
    exit 1
  fi
  bash "$tmp/bootstrap.sh"
)
```

The script installs missing Git and download tools on Debian/Arch (requires `sudo`), then clones to `~/dotfiles` and runs setup. On macOS, finish the Command Line Tools prompt if shown, then rerun the command. See [Nix bootstrap requirements](docs/unix.md#nix-and-home-manager-bootstrap) and [Linux Rex authentication](docs/unix.md#rex-on-linux).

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

Requires PowerShell 5.1+ or 7 and WinGet. Close Anki and Obsidian, then paste this as your normal user to fetch and run [`bootstrap.ps1`](scripts/bootstrap.ps1):

```powershell
& {
    $ErrorActionPreference = 'Stop'
    $tmp = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('dotfiles-' + [guid]::NewGuid()))
    try {
        $script = Join-Path $tmp.FullName 'bootstrap.ps1'
        $url = 'https://raw.githubusercontent.com/QuanDo2000/dotfiles/main/scripts/bootstrap.ps1'
        Invoke-WebRequest -UseBasicParsing -MaximumRedirection 0 -Uri $url -OutFile $script
        & $script
        if ($LASTEXITCODE -ne 0) { throw "Bootstrap failed (exit code $LASTEXITCODE)." }
    } finally {
        Remove-Item -LiteralPath $tmp.FullName -Recurse -Force
    }
}
```

The script installs Git if missing, then clones to `$HOME\Documents\Projects\dotfiles` and runs setup. Windows may prompt for elevation. See [Windows setup](docs/windows.md) if your execution policy blocks the script.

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
