# Standalone: download and review this file before running it in PowerShell.
$ErrorActionPreference = 'Stop'

$checkout = if ($env:DOTFILES_DIR) {
    $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($env:DOTFILES_DIR)
} else {
    Join-Path $HOME 'Documents\Projects\dotfiles'
}
if (Test-Path -LiteralPath $checkout) {
    throw "Checkout path already exists: $checkout. For an existing clone, run its dotfile.ps1 launcher."
}

$winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $winget) { throw 'WinGet is required. Install or update App Installer from the Microsoft Store, then rerun this script.' }

$git = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $git) {
    & $winget.Source install --id Git.Git --exact --source winget --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -ne 0) { throw "WinGet could not install Git (exit code $LASTEXITCODE)." }

    # Installers update the registered PATH, not this PowerShell process.
    $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = (@($env:Path, $machinePath, $userPath) -split ';' | Where-Object { $_ } | Select-Object -Unique) -join ';'
    $git = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $git) { throw 'Git is still unavailable. Open a new PowerShell window and rerun this script.' }
}

[IO.Directory]::CreateDirectory((Split-Path -Parent $checkout)) | Out-Null
& $git.Source clone https://github.com/QuanDo2000/dotfiles.git $checkout
if ($LASTEXITCODE -ne 0) { throw "Git could not clone dotfiles (exit code $LASTEXITCODE)." }

$previousCheckout = $env:DOTFILES_DIR
try {
    $env:DOTFILES_DIR = $checkout
    & (Get-Process -Id $PID).Path -NoProfile -File (Join-Path $checkout 'dotfile.ps1')
    $setupExitCode = $LASTEXITCODE
} finally {
    $env:DOTFILES_DIR = $previousCheckout
}
exit $setupExitCode
