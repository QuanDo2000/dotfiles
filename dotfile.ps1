param(
    # When set, skip main dispatch so the script can be
    # dot-sourced by tests to load functions without side effects.
    [switch]$NoMain,
    # Internal recursion guard used only after UpdateRepo starts this script again.
    [switch]$AfterUpdate,
    [Alias('d')][switch]$Dry,
    [Alias('f')][switch]$Force,
    [Alias('q')][switch]$Quiet,
    [Alias('h')][switch]$Help,
    [Parameter(Position = 0)][string]$Command = 'all',
    [Parameter(Position = 1)][string]$UpdateTarget = ''
)

$ErrorActionPreference = "Stop"

function Resolve-DotfilesDir($Override, $ScriptPath) {
    if ($Override) {
        return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Override)
    }
    $scriptItem = Get-Item -LiteralPath $ScriptPath
    $scriptReal = if ($scriptItem.Target) { $scriptItem.Target } else { $ScriptPath }
    return (Resolve-Path (Split-Path $scriptReal -Parent)).Path
}

# Global variables.
# Don't re-initialise $script:Dry/Quiet/Force here - at a script's top level,
# `$script:X` is the same variable as the param `$X`, so re-assigning would
# clobber values the binder just set from `-d`/`-f`/`-q` flags. Switch params
# already default to $false, which is all the reset was ever providing.
# Resolve symlink so invoking via ~\.local\bin points back to the real repo.
# Allow override via $env:DOTFILES_DIR so the install path is not hardcoded.
$script:DotfilesDir = Resolve-DotfilesDir $env:DOTFILES_DIR $PSCommandPath
$script:RexPreviewId = 'Superlogical.RexServer.Preview'
$script:RexWingetPackage = @('--id', $script:RexPreviewId, '--exact', '--source', 'rex', '--scope', 'user')

# Human-readable output only; do not write log messages to the success stream.
function Write-Log($label, [string]$msg, $color) {
    $prefix = "  [$label] "
    if (-not [Console]::IsOutputRedirected -and $Host.UI.SupportsVirtualTerminal -and
        $env:TERM -ne 'dumb' -and -not $env:NO_COLOR) {
        $escape = [char]27
        $prefix = "  [$escape[${color}m$label$escape[0m] "
    }
    Write-Host ($prefix + ($msg -replace '\r?\n', "`n         "))
}

function Info($msg) {
    if ($script:Quiet) { return }
    $label = if ($script:Dry) { 'DRY ' } else { 'INFO' }
    Write-Log $label $msg 34
}
function Success($msg) {
    # Operations may be skipped in dry runs; never claim they completed.
    if (-not $script:Quiet -and -not $script:Dry) { Write-Log ' OK ' $msg 32 }
}
function Ask($msg) { Write-Log 'ASK ' $msg 33 }
function Warn($msg) { Write-Log 'WARN' $msg 33 }
function FailSoft($msg) { Write-Log 'FAIL' $msg 31 }
function Fail($msg) { FailSoft $msg; exit 1 }

# File helpers
function PromptAction($destination, $sourceName) {
    Ask "File already exists: $destination ($sourceName)`n[s]kip, [S]kip all, [o]verwrite, [O]verwrite all, [b]ackup, [B]ackup all, [c]ancel (then Enter)"
    while ($true) {
        $choice = [System.Console]::ReadLine()
        if ($null -eq $choice -or $choice -ieq 'c') {
            Fail "Link setup cancelled at $destination; this conflict was not changed"
        }
        if ($choice -cmatch '^[sSoObB]$') { return $choice }
        Warn 'Invalid choice. Enter s, S, o, O, b, B, or c to cancel.'
    }
}

function Get-LinkConflict($source, $destination) {
    $current = Get-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue
    if ($null -eq $current) { return $null }

    [pscustomobject]@{
        Item = $current
        AlreadyLinked = ($current.Target -eq $source)
    }
}

function Test-SymlinkPrivilegeError($exception) {
    while ($exception) {
        if ($exception -is [System.UnauthorizedAccessException] -or
            $exception.NativeErrorCode -eq 1314 -or
            $exception.HResult -eq -2147023582 -or
            $exception.Message -match 'required privilege|privilege required') {
            return $true
        }
        $exception = $exception.InnerException
    }
    return $false
}

function Test-CanCreateSymlink {
    if ($script:SymlinkPrivilegeChecked) { return $true }

    # Check once before changing a config.
    $probe = Join-Path ([IO.Path]::GetTempPath()) "dotfiles-link-$([Guid]::NewGuid().ToString('N'))"
    try {
        New-Item -ItemType SymbolicLink -Path $probe -Target $PSCommandPath -ErrorAction Stop | Out-Null
    } catch {
        if (-not (Test-SymlinkPrivilegeError $_.Exception)) { throw }
        return $false
    }
    Remove-Item -LiteralPath $probe -Force -ErrorAction Stop
    $script:SymlinkPrivilegeChecked = $true
    return $true
}

function Assert-SymlinkPrivilege {
    if (-not (Test-CanCreateSymlink)) {
        throw 'Cannot create Windows symlinks in this session. Use PowerShell 7 with Windows Developer Mode if permitted, or open PowerShell as administrator under the same account and run .\dotfile.ps1 symlinks from the repository.'
    }
}

function New-Symlink($source, $destination) {
    $parent = Split-Path $destination -Parent
    if ($parent -and -not (Test-Path $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    New-Item -ItemType SymbolicLink -Path $destination -Target $source -ErrorAction Stop | Out-Null
}

function LinkPath($source, $destination, [bool]$isDirectory = $false) {
    Info "Linking $(if ($isDirectory) { 'directory ' })$source to $destination"
    if ($script:Dry) { return }

    $skip = $false
    $overwrite = $false
    $backup = $false
    $conflict = Get-LinkConflict $source $destination
    if ($conflict) {
        if ($conflict.AlreadyLinked) {
            Success "Skipped $destination (already linked)"
            return
        }

        if ($script:SkipAll) {
            Success "Skipped $source"
            return
        }

        if ($isDirectory) {
            $overwrite = $script:Force
            $backup = -not $script:Force
        } elseif (-not $script:OverwriteAll -and -not $script:BackupAll -and -not $script:SkipAll) {
            switch -CaseSensitive (PromptAction $destination (Split-Path $source -Leaf)) {
                'o' { $overwrite = $true }
                'O' { $script:OverwriteAll = $true }
                'b' { $backup = $true }
                'B' { $script:BackupAll = $true }
                's' { $skip = $true }
                'S' { $script:SkipAll = $true }
                default { throw 'Unexpected link-conflict choice' }
            }
        }

        if ($script:SkipAll -or $skip) {
            Success "Skipped $source"
            return
        }

        Assert-SymlinkPrivilege
        if ($script:OverwriteAll -or $overwrite) {
            $recurse = $conflict.Item.PSIsContainer -and -not $conflict.Item.LinkType
            Remove-Item $destination -Force -Recurse:$recurse
            Success "Removed $destination"
        }
        if ($script:BackupAll -or $backup) {
            $backupPath = "$destination.bak"
            for ($suffix = 1; Get-Item -LiteralPath $backupPath -Force -ErrorAction SilentlyContinue; $suffix++) {
                $backupPath = "$destination.bak.$suffix"
            }
            Rename-Item -LiteralPath $destination -NewName (Split-Path $backupPath -Leaf) -ErrorAction Stop
            Success "Moved $destination to $backupPath"
        }
    } else {
        Assert-SymlinkPrivilege
    }

    New-Symlink $source $destination
    Success "Linked $source to $destination"
}

function Invoke-Winget($FailureMessage, [string[]]$Arguments) {
    if ($Arguments -contains 'Anki.Anki') { Assert-AnkiClosed }
    if ($Arguments -contains 'Obsidian.Obsidian') { Assert-ObsidianClosed }
    winget @Arguments --disable-interactivity --accept-package-agreements --accept-source-agreements
    $exitCode = $LASTEXITCODE
    # WinGet reports an already-current package as APPINSTALLER_CLI_ERROR_UPDATE_NOT_APPLICABLE.
    if ($Arguments[0] -eq 'upgrade' -and $exitCode -eq -1978335189) { return }
    if ($exitCode -eq -1978335212 -and $Arguments.Count -eq 4 -and
        $Arguments[0] -eq 'upgrade' -and $Arguments[1] -eq '--id' -and $Arguments[3] -eq '--exact') {
        # ID lookup can fail when the installed release is newer than the catalog.
        # Export still correlates it and marks its version as "> <catalog version>".
        try { $installed = @(Get-InstalledWingetPackages -IncludeVersions) }
        catch { throw "$FailureMessage; installed-version check failed: $($_.Exception.Message)" }
        $package = @($installed | Where-Object { $_.PackageIdentifier -eq $Arguments[2] })
        if ($package.Count -eq 1 -and $package[0].Version -match '^> \S+$') {
            Warn "Skipped upgrade for $($Arguments[2]): installed version is newer than the WinGet catalog ($($package[0].Version))"
            return
        }
    }
    if ($exitCode -ne 0) { throw $FailureMessage }
}

function UpdateRepo {
    Info "Updating dotfiles repo..."
    if (-not $script:Dry) {
        git -C $script:DotfilesDir pull --rebase --autostash
        if ($LASTEXITCODE -ne 0) { Fail "Failed to pull dotfiles repo" }
    }
    Success "Finished updating repo"
}

function Get-InstalledWingetPackages {
    param([switch]$IncludeVersions)
    $output = Join-Path ([IO.Path]::GetTempPath()) "winget-$([Guid]::NewGuid().ToString('N')).json"
    try {
        winget export --output $output --include-versions --disable-interactivity --accept-source-agreements | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'winget package inventory failed' }
        $packages = @((Get-Content -Raw -LiteralPath $output | ConvertFrom-Json).Sources.Packages)
        if ($IncludeVersions) { return $packages }
        return @($packages.PackageIdentifier)
    } finally {
        Remove-Item -LiteralPath $output -Force -ErrorAction SilentlyContinue
    }
}

function Get-WingetPackages {
    @(
        "Microsoft.PowerShell", "Git.Git", "GitHub.cli", "GnuPG.Gpg4win", "Microsoft.WindowsTerminal",
        "Neovim.Neovim", "Starship.Starship", "JesseDuffield.lazygit",
        "BurntSushi.ripgrep.MSVC", "sharkdp.fd",
        "tree-sitter.tree-sitter-cli", "BrechtSanders.WinLibs.POSIX.UCRT", "LLVM.LLVM", "odin-lang.Odin", "Rustlang.Rustup",
        "Schniz.fnm", "jj-vcs.jj", "ajeetdsouza.zoxide",
        "Python.Python.3.14", "Notepad++.Notepad++", "koalaman.shellcheck", "Anki.Anki", "Obsidian.Obsidian"
    )
}

function Get-RequiredCommands {
    @(
        "git", "gh", "gpg", "nvim", "starship", "fd", "rg", "lazygit",
        "fnm", "node", "jj", "zoxide", "pi",
        "py",
        "bash-language-server", "shellcheck", "tree-sitter", "gcc", "clang", "odin",
        "rustc", "cargo", "rustfmt", "clippy-driver"
    )
}

function Invoke-NativeChecked($FailureMessage, [scriptblock]$Command) {
    & $Command
    if ($LASTEXITCODE -ne 0) { throw $FailureMessage }
}

function Expand-WindowsTarArchive($Archive, $Destination) {
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    if (-not (Test-Path -LiteralPath $tar -PathType Leaf)) { throw 'Windows tar command not found' }
    & $tar -xzf $Archive -C $Destination
}

function InstallPackages {
    param(
        [switch]$Update,
        [System.Collections.Generic.List[string]]$UpgradeFailures
    )
    Info "Installing packages..."
    if ($script:Dry) { return }

    $wingetPkgs = @(Get-WingetPackages)
    Info "Checking winget packages ($($wingetPkgs.Count) total)..."
    $installed = @(Get-InstalledWingetPackages)
    $missing = @($wingetPkgs | Where-Object { $_ -notin $installed })
    if ($missing.Count -gt 0) {
        Info "Installing $($missing.Count) missing winget package(s): $($missing -join ', ')"
        foreach ($pkg in $missing) {
            Invoke-Winget "winget install $pkg failed" @('install', '--id', $pkg, '--exact')
        }
    } else {
        Success "All winget packages already installed"
    }

    if ($Update) {
        Info "Upgrading managed winget packages..."
        foreach ($pkg in $wingetPkgs) {
            try {
                Invoke-Winget "winget upgrade $pkg failed" @('upgrade', '--id', $pkg, '--exact')
            } catch {
                if ($null -eq $UpgradeFailures) { throw }
                $UpgradeFailures.Add($_.Exception.Message)
                Warn "$($_.Exception.Message); continuing with remaining updates"
            }
        }
    }

    AddToUserPath (Join-Path $env:ProgramFiles 'LLVM\bin')
    AddToUserPath (Join-Path $env:USERPROFILE '.cargo\bin')
    # WinGet updates persistent PATH, not the installer process's environment.
    Refresh-ProcessPath
    if ($Update) {
        Invoke-NativeChecked 'rustup update stable failed' { rustup update stable }
    }
    Success "Finished installing packages"
}

function Test-RexWingetSource {
    # WinGet uses nonzero exit codes for expected states; interpret them here.
    $PSNativeCommandUseErrorActionPreference = $false
    $details = winget source export --name rex --disable-interactivity 2>$null
    switch ($LASTEXITCODE) {
        0 { }
        -1978335214 { return $false } # APPINSTALLER_CLI_ERROR_SOURCE_NAME_DOES_NOT_EXIST
        default { throw "Could not check the Rex WinGet source (exit $LASTEXITCODE)" }
    }
    try { $source = ($details -join "`n") | ConvertFrom-Json }
    catch { throw 'WinGet returned invalid Rex source details' }
    if ($source.Name -ne 'rex' -or $source.Arg -cne 'https://pkgs.superlogical.com/rex/winget' -or
        $source.Type -ne 'Microsoft.Rest' -or $source.Explicit -isnot [bool] -or -not $source.Explicit) {
        Warn 'Ignoring the registered rex WinGet source because it does not match the official explicit source; see the Rex Windows installation docs'
        return $false
    }
    return $true
}

function Test-RexPreviewInstalled {
    $PSNativeCommandUseErrorActionPreference = $false
    $package = $script:RexWingetPackage
    winget list @package --disable-interactivity --accept-source-agreements *> $null
    switch ($LASTEXITCODE) {
        0 { return $true }
        -1978335212 { return $false } # APPINSTALLER_CLI_ERROR_NO_APPLICATIONS_FOUND
        default { throw "Could not check the installed Rex Preview package (exit $LASTEXITCODE)" }
    }
}

function Get-RexPreviewInstallLocation {
    # WinGet records per-user portable packages in Add/Remove Programs.
    $entries = @(Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$($script:RexPreviewId)_*" -ErrorAction SilentlyContinue |
        Where-Object { $_.WinGetPackageIdentifier -eq $script:RexPreviewId -and $_.WinGetSourceIdentifier -eq 'pkgs.superlogical.com/rex/winget' })
    if ($entries.Count -ne 1 -or -not $entries[0].InstallLocation) {
        throw 'Could not find the registered per-user Rex Preview install location; use the WinGet zip, not the MSI'
    }
    return $entries[0].InstallLocation
}

function Get-RexExecutable {
    $rex = Get-Command rex.exe -CommandType Application -ErrorAction SilentlyContinue
    if (-not $rex) {
        throw 'Rex Preview is not on PATH; open a fresh terminal and rerun dotfile.ps1 packages'
    }
    # WinGet may expose a portable executable via a symlink on PATH.
    $path = $rex.Source
    $item = Get-Item -LiteralPath $path -Force
    if ($item.LinkType -eq 'SymbolicLink') {
        $target = [string]@($item.Target)[0]
        $path = [IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($path), $target))
    }
    $registeredPath = Join-Path (Get-RexPreviewInstallLocation) 'rex.exe'
    if ([IO.Path]::GetFullPath($path) -ne [IO.Path]::GetFullPath($registeredPath)) {
        throw "Rex on PATH is not the managed WinGet Preview: $($rex.Source). Check for a competing installation or open a fresh terminal."
    }
    return $path
}

function Sync-RexPackage {
    param([switch]$Update)
    Info 'Managing Rex Preview if the official rex WinGet source is registered...'
    if ($script:Dry) { return }
    if (-not (Test-RexWingetSource)) {
        Info 'Skipping Rex Preview: register the official tester source from the Rex Windows installation docs to opt in'
        return
    }

    $PSNativeCommandUseErrorActionPreference = $false
    if (-not (Test-RexPreviewInstalled)) {
        Invoke-Winget 'Rex Preview install failed' (@('install') + $script:RexWingetPackage)
    } elseif ($Update) {
        if (Get-Process -Name rex -ErrorAction SilentlyContinue) {
            Warn 'Skipping Rex upgrade while Rex is running; save your sessions and close Rex before updating'
        } else {
            Invoke-Winget 'Rex Preview upgrade failed' (@('upgrade') + $script:RexWingetPackage)
        }
    }

    Refresh-ProcessPath
    $null = Get-RexExecutable
}

function UpgradeNativePackages {
    Info "Upgrading native WinGet packages..."
    if ($script:Dry) {
        Info 'Would run: winget upgrade --all --disable-interactivity --accept-package-agreements --accept-source-agreements'
    } else {
        Assert-AnkiClosed
        Assert-ObsidianClosed
        Invoke-Winget 'winget upgrade failed' @('upgrade', '--all')
        Success 'Finished upgrading native WinGet packages'
    }
    if (Get-Command hermes -ErrorAction SilentlyContinue) {
        if ($script:Dry) {
            Info 'Would run: hermes update'
        } else {
            Info 'Updating Hermes (its updater may restart Hermes services)...'
            Invoke-NativeChecked 'Hermes update failed' { hermes update }
            Success 'Finished updating Hermes'
        }
    }
}

function Get-StreamSha256($Stream) {
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha256.ComputeHash($Stream)) -replace '-', '').ToLowerInvariant() } finally { $sha256.Dispose() }
}

function Get-FileSha256($Path) {
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try { return Get-StreamSha256 $stream } finally { $stream.Dispose() }
}

function Grant-FontReadAccess($Path) {
    foreach ($sid in 'S-1-15-2-1', 'S-1-15-2-2') {
        icacls $Path /grant "*$sid`:(OI)(CI)(RX)" /Q | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Failed to grant packaged apps font access" }
    }
}

function Get-FiraCodeNerdFontRelease {
    $path = Join-Path $script:DotfilesDir 'packages\firacode-nerd-font-release.json'
    $pins = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
    $expectedUrl = "https://github.com/ryanoasis/nerd-fonts/releases/download/v$($pins.version)/FiraCode.zip"
    if ($pins.version -isnot [string] -or $pins.version -cnotmatch '^[0-9]+\.[0-9]+\.[0-9]+$' -or
        $pins.url -isnot [string] -or $pins.url -cne $expectedUrl -or
        $pins.sha256 -isnot [string] -or $pins.sha256 -cnotmatch '^[0-9a-f]{64}$') {
        throw "Invalid FiraCode Nerd Font release manifest: $path"
    }
    return $pins
}

function InstallFiraCodeNerdFont {
    Info "Installing FiraCode Nerd Font..."
    if ($script:Dry) { return }

    $pins = Get-FiraCodeNerdFontRelease
    $version = $pins.version
    $fontDir = Join-Path $env:LOCALAPPDATA "Microsoft\Windows\Fonts"
    $styles = @('Bold', 'Light', 'Medium', 'Regular', 'Retina', 'SemiBold')
    $families = @('FiraCodeNerdFont', 'FiraCodeNerdFontMono', 'FiraCodeNerdFontPropo')
    $complete = $true
    foreach ($family in $families) {
        foreach ($style in $styles) {
            if (-not (Test-Path -LiteralPath (Join-Path $fontDir "$family-$style-$version.ttf") -PathType Leaf)) {
                $complete = $false
                break
            }
        }
        if (-not $complete) { break }
    }
    if ($complete -and -not $script:Force) {
        $registry = "HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts"
        Grant-FontReadAccess $fontDir
        foreach ($family in $families) {
            foreach ($style in $styles) {
                $baseName = "$family-$style"
                $target = Join-Path $fontDir "$baseName-$version.ttf"
                New-ItemProperty -Path $registry -Name "$baseName (TrueType)" -Value $target -Force | Out-Null
            }
        }
        Success "FiraCode Nerd Font $version already installed"
        return
    }

    $archive = Join-Path ([IO.Path]::GetTempPath()) "FiraCode-$([Guid]::NewGuid().ToString('N')).zip"
    $extract = Join-Path ([IO.Path]::GetTempPath()) "FiraCode-$([Guid]::NewGuid().ToString('N'))"
    try {
        Invoke-WebRequest -Uri $pins.url -OutFile $archive -UseBasicParsing
        if ((Get-FileSha256 $archive) -ne $pins.sha256) {
            throw "FiraCode Nerd Font checksum mismatch"
        }
        Expand-Archive -LiteralPath $archive -DestinationPath $extract
        $registry = "HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts"
        $fonts = @(Get-ChildItem -LiteralPath $extract -File | Where-Object Extension -In '.ttf', '.otf')
        if ($fonts.Count -eq 0) { throw "FiraCode Nerd Font archive contains no fonts" }
        New-Item -ItemType Directory -Force -Path $fontDir | Out-Null
        Grant-FontReadAccess $fontDir
        foreach ($font in $fonts) {
            $targetName = "$($font.BaseName)-$version$($font.Extension)"
            $target = Join-Path $fontDir $targetName
            if (-not (Test-Path -LiteralPath $target) -or (Get-FileSha256 $font.FullName) -ne (Get-FileSha256 $target)) {
                Copy-Item -LiteralPath $font.FullName -Destination $target -Force
            }
            New-ItemProperty -Path $registry -Name "$($font.BaseName) (TrueType)" -Value $target -Force | Out-Null
        }
    } finally {
        Remove-Item -LiteralPath $archive, $extract -Recurse -Force -ErrorAction SilentlyContinue
    }

    Success "Finished installing FiraCode Nerd Font"
}

function Refresh-ProcessPath {
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath = Get-UserPath
    $env:Path = (@($env:Path, $machinePath, $userPath) -split ';' | Where-Object { $_ } | Select-Object -Unique) -join ';'
}

function Get-PiExtensionsPins {
    $path = Join-Path $script:DotfilesDir "packages\pi-extensions-release.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Pi extension release pins not found: $path" }
    $pins = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
    if ([string]$pins.releaseId -notmatch '^[0-9a-f]{64}$') { throw "Invalid Pi extension release ID" }
    if ([string]$pins.node.version -notmatch '^\d+\.\d+\.\d+$') { throw "Invalid Pi extension Node version" }
    if ([string]$pins.node.abi -notmatch '^\d+$') { throw "Invalid Pi extension Node ABI" }
    return $pins
}

function InstallFnm {
    Info "Installing Node.js LTS via fnm..."
    if ($script:Dry) { return }

    if (-not (Get-Command fnm -ErrorAction SilentlyContinue)) {
        Refresh-ProcessPath
    }
    if (-not (Get-Command fnm -ErrorAction SilentlyContinue)) {
        throw "fnm not found on PATH. Install fnm or open a new shell, then re-run 'dotfile.ps1 update ai'."
    }

    $nodeVersion = [string](Get-PiExtensionsPins).node.version
    fnm env --use-on-cd --shell powershell | Out-String | Invoke-Expression
    Invoke-NativeChecked "fnm install $nodeVersion failed" { fnm install $nodeVersion }
    Invoke-NativeChecked "fnm use $nodeVersion failed" { fnm use $nodeVersion }
    Invoke-NativeChecked "fnm default $nodeVersion failed" { fnm default $nodeVersion }

    Success "Finished installing pinned Node.js"
}

function Assert-AnkiClosed {
    if (Get-Process -Name anki -ErrorAction SilentlyContinue) {
        throw 'Close Anki before installing or updating Anki and its add-ons, then retry.'
    }
}

function Get-AnkiAddonState($Addon) {
    if ($Addon.id -cnotmatch '\A[0-9]+\z' -or $Addon.config -isnot [pscustomobject]) {
        throw 'Invalid managed Anki add-on entry'
    }
    $target = Join-Path $env:APPDATA "Anki2/addons21/$($Addon.id)"
    $entryPoint = Join-Path $target '__init__.py'
    $metaPath = Join-Path $target 'meta.json'
    Assert-NoReparsePointPath $entryPoint 'Anki add-on'
    Assert-NoReparsePointPath $metaPath 'Anki metadata'
    if (-not (Test-Path -LiteralPath $entryPoint -PathType Leaf)) {
        return $null
    }
    $exists = Test-Path -LiteralPath $metaPath
    $meta = if ($exists) { Get-Content -Raw -LiteralPath $metaPath -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{} }
    if ($meta -isnot [pscustomobject]) { throw "Invalid Anki metadata: $metaPath" }
    if (-not $meta.PSObject.Properties['config']) { $meta | Add-Member -NotePropertyName config -NotePropertyValue ([pscustomobject]@{}) }
    if ($meta.config -isnot [pscustomobject]) { throw "Invalid Anki config: $metaPath" }
    $changedSettings = @(foreach ($property in $Addon.config.PSObject.Properties) {
        $actual = $meta.config.PSObject.Properties[$property.Name]
        if (-not $actual -or (ConvertTo-Json -InputObject $actual.Value -Depth 100 -Compress) -cne
                (ConvertTo-Json -InputObject $property.Value -Depth 100 -Compress)) { $property }
    })
    return [pscustomobject]@{ Path = $metaPath; Exists = $exists; Metadata = $meta; ChangedSettings = $changedSettings }
}

function Get-AnkiAddonInstallHint($Addons) {
    $names = ($Addons | ForEach-Object { "$($_.name) ($($_.id))" }) -join ', '
    return "Missing required Anki add-ons: $names. Install them via Anki: Tools > Add-ons > Get Add-ons. Then close Anki and retry."
}

function Expand-AnkiAddonArchive($Archive, $Destination) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        if ($zip.Entries.Count -gt 1000) { throw 'Anki add-on archive has too many files' }
        $unpacked = 0L
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName
            if ($name.EndsWith('/')) { $name = $name.Substring(0, $name.Length - 1) }
            foreach ($part in $name.Split('/')) {
                if (!$part -or $part -match '[\\:\x00-\x1f<>"|?*]|[. ]\z' -or
                    $part -match '^(CON|PRN|AUX|NUL|CON(IN|OUT)\$|COM[0-9\u00b9\u00b2\u00b3]|LPT[0-9\u00b9\u00b2\u00b3])(\.|$)') {
                    throw "Unsafe path in Anki add-on archive: $name"
                }
            }
            if ($name -ieq 'meta.json' -or -not $seen.Add($name)) {
                throw "Reserved or duplicate path in Anki add-on archive: $name"
            }
            $unpacked += $entry.Length
            if ($unpacked -gt 64MB) { throw 'Anki add-on archive exceeds the unpacked size limit' }
        }
    } finally { $zip.Dispose() }
    Expand-Archive -LiteralPath $Archive -DestinationPath $Destination
}

function Install-MissingAnkiAddon($Addon) {
    $pin = $Addon.archive
    if ($Addon.id -cnotmatch '\A[0-9]+\z' -or $pin.sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or
        $pin.mod -cnotmatch '\A[1-9][0-9]{0,11}\z' -or $pin.min_point_version -cnotmatch '\A[0-9]{1,8}\z' -or
        $pin.max_point_version -cnotmatch '\A-?[0-9]{1,8}\z' -or $pin.branch_index -cnotmatch '\A[0-9]{1,4}\z') {
        throw 'No valid reviewed Anki add-on archive pin'
    }
    $root = Join-Path $env:APPDATA 'Anki2/addons21'
    $target = Join-Path $root $Addon.id
    Assert-NoReparsePointPath $target 'Anki add-on destination'
    if (Test-Path -LiteralPath $target) { throw 'Existing add-on directory has no entry point; leaving it untouched' }
    Assert-AnkiClosed
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    # Stage beside addons21, on the same volume but where Anki cannot load it.
    $stage = Join-Path (Split-Path $root -Parent) ('.dotfile-anki-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage | Out-Null
    try {
        $archive = Join-Path $stage 'addon.zip'
        $payload = Join-Path $stage 'addon'
        $url = "https://ankiweb.net/svc/shared/download-addon/$($Addon.id)?t=$($pin.mod)&minpt=$($pin.min_point_version)&maxpt=$($pin.max_point_version)&bidx=$($pin.branch_index)"
        Info "Installing missing Anki add-on: $($Addon.name) ($($Addon.id))"
        Invoke-WebRequest -Uri $url -OutFile $archive -UseBasicParsing -MaximumRedirection 0 -TimeoutSec 30
        if ((Get-FileSha256 $archive) -cne $pin.sha256) { throw 'AnkiWeb archive checksum mismatch' }
        Expand-AnkiAddonArchive $archive $payload
        if (-not (Test-Path -LiteralPath (Join-Path $payload '__init__.py') -PathType Leaf)) {
            throw 'Anki add-on archive has no root __init__.py'
        }
        $meta = [ordered]@{
            name = $Addon.name
            mod = [long]$pin.mod
            min_point_version = [int]$pin.min_point_version
            max_point_version = [int]$pin.max_point_version
            branch_index = [int]$pin.branch_index
            config = $Addon.config
        }
        $manifestPath = Join-Path $payload 'manifest.json'
        if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
            $manifest = Get-Content -Raw -LiteralPath $manifestPath -Encoding UTF8 | ConvertFrom-Json
            if ($null -ne $manifest.conflicts) {
                if ($manifest.conflicts -isnot [array]) { throw 'Invalid Anki add-on conflict list' }
                foreach ($conflict in $manifest.conflicts) {
                    if ($conflict -cnotmatch '\A[A-Za-z0-9_-]+\z') { throw 'Invalid conflicting Anki add-on name' }
                    if (Test-Path -LiteralPath (Join-Path $root "$conflict/__init__.py") -PathType Leaf) {
                        throw "Conflicting add-on '$conflict' is installed; resolve it in Anki first"
                    }
                }
                $meta.conflicts = $manifest.conflicts
            }
        }
        [IO.File]::WriteAllText((Join-Path $payload 'meta.json'), ($meta | ConvertTo-Json -Depth 100 -WarningAction Stop), [Text.UTF8Encoding]::new($false))
        Assert-AnkiClosed
        Assert-NoReparsePointPath $target 'Anki add-on destination'
        # Directory.Move fails (rather than overwriting) if another installer wins the race.
        [IO.Directory]::Move($payload, $target)
    } finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
}

function Sync-AnkiAddonSettings([System.Collections.Generic.List[string]]$UpdateFailures) {
    Info 'Syncing managed Anki add-on settings...'
    if ($script:Dry) { return }
    Assert-AnkiClosed
    $addons = Get-Content -Raw -LiteralPath (Join-Path $script:DotfilesDir 'config/windows/anki-addons.json') -Encoding UTF8 | ConvertFrom-Json
    $missing = @()
    $installErrors = @()
    foreach ($addon in $addons) {
        $state = Get-AnkiAddonState $addon
        if (-not $state) {
            try {
                Install-MissingAnkiAddon $addon
            } catch {
                $missing += $addon
                $installErrors += "$($addon.name) ($($addon.id)): $($_.Exception.Message)"
            }
            continue  # A fresh install already includes managed settings.
        }
        $meta = $state.Metadata
        $legacy = $null -ne $meta.PSObject.Properties['dotfile_sha256']
        if (-not $legacy -and -not $meta.disabled -and $state.ChangedSettings.Count -eq 0) { continue }
        foreach ($property in $state.ChangedSettings) {
            $meta.config | Add-Member -NotePropertyName $property.Name -NotePropertyValue $property.Value -Force
        }
        if ($meta.disabled) { $meta.disabled = $false }
        if ($legacy) {
            # Undo the old dotfiles update lock once; leave future Anki choices alone.
            $meta | Add-Member -NotePropertyName update_enabled -NotePropertyValue $true -Force
            $meta.PSObject.Properties.Remove('dotfile_sha256')
        }
        $temp = Join-Path (Split-Path $state.Path -Parent) ('.dotfile-meta-' + [Guid]::NewGuid().ToString('N'))
        try {
            [IO.File]::WriteAllText($temp, ($meta | ConvertTo-Json -Depth 100 -WarningAction Stop), [Text.UTF8Encoding]::new($false))
            Assert-AnkiClosed
            if ($state.Exists) {
                [IO.File]::Replace($temp, $state.Path, [NullString]::Value)
            } else {
                [IO.File]::Move($temp, $state.Path)
            }
        } finally { Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue }
    }
    if ($missing.Count -gt 0) {
        $hint = ($installErrors + (Get-AnkiAddonInstallHint $missing)) -join "`n"
        if ($null -eq $UpdateFailures) { throw $hint }
        $UpdateFailures.Add($hint)
        Warn "$hint Continuing with remaining updates."
        return
    }
    Success 'Finished syncing managed Anki add-on settings'
}

function Assert-ObsidianClosed {
    if (Get-Process -Name Obsidian -ErrorAction SilentlyContinue) {
        throw 'Close Obsidian before updating its application or settings, then retry.'
    }
}

function Get-ObsidianVaultPath {
    if ($env:DOTFILE_OBSIDIAN_VAULT) {
        if (-not [IO.Path]::IsPathRooted($env:DOTFILE_OBSIDIAN_VAULT)) { throw 'DOTFILE_OBSIDIAN_VAULT must be an absolute path' }
        $vault = $env:DOTFILE_OBSIDIAN_VAULT
    } else {
        $registry = Join-Path $env:APPDATA 'obsidian/obsidian.json'
        $vaults = @()
        if (Test-Path -LiteralPath $registry) {
            $settings = Get-Content -Raw -LiteralPath $registry | ConvertFrom-Json
            $vaults = @($settings.vaults.PSObject.Properties | ForEach-Object { $_.Value.path })
        }
        if ($vaults.Count -ne 1) { throw 'Open one vault in Obsidian first, or set DOTFILE_OBSIDIAN_VAULT to select the existing vault to manage.' }
        $vault = $vaults[0]
    }
    if (-not (Test-Path -LiteralPath $vault -PathType Container)) { throw "Obsidian vault unavailable: $vault" }
    return $vault
}

function Get-ObsidianSettings {
    # debt: owns settings, not plugin/theme binaries; add reviewed release pins if fresh-vault runtime provisioning is required.
    $manifest = Join-Path $script:DotfilesDir 'config/shared/obsidian/settings-manifest.json'
    $files = Get-Content -Raw -LiteralPath $manifest | ConvertFrom-Json
    foreach ($relative in $files) {
        $source = Join-Path $script:DotfilesDir "config/windows/obsidian/$relative"
        if (-not (Test-Path -LiteralPath $source)) { $source = Join-Path $script:DotfilesDir "config/shared/obsidian/$relative" }
        [pscustomobject]@{ RelativePath = $relative; Source = $source }
    }
}

function Sync-ObsidianSettings {
    Info 'Syncing selected Obsidian settings...'
    if ($script:Dry) { return }
    Assert-ObsidianClosed
    $root = Join-Path (Get-ObsidianVaultPath) '.obsidian'
    $files = @(Get-ObsidianSettings)
    foreach ($file in $files) {
        # Obsidian settings can contain empty JSON keys, which PSCustomObject cannot represent.
        $json = Get-Content -Raw -LiteralPath $file.Source -Encoding UTF8
        if ($PSVersionTable.PSVersion.Major -ge 6) { $null = ConvertFrom-Json -InputObject $json -AsHashtable }
        else {
            Add-Type -AssemblyName System.Web.Extensions
            $null = [Web.Script.Serialization.JavaScriptSerializer]::new().DeserializeObject($json)
        }
        Assert-NoReparsePointPath (Join-Path $root $file.RelativePath) 'Obsidian settings'
    }
    foreach ($file in $files) {
        $target = Join-Path $root $file.RelativePath
        New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
        Assert-ObsidianClosed
        Copy-FileWithRollback $file.Source $target 'Obsidian settings copy' -KeepBackup
    }
    Success 'Finished syncing selected Obsidian settings'
}

function InstallManagedPackages {
    InstallPackages
    Sync-RexPackage
    Sync-AnkiAddonSettings
    Sync-ObsidianSettings
    InstallFiraCodeNerdFont
    InstallAi
}

function Get-PinnedPiRelease {
    $path = Join-Path $script:DotfilesDir 'packages\pi-agent-release.json'
    $pins = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
    $versionPattern = '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$'
    $hashPattern = '^sha256-[A-Za-z0-9+/]{43}=$'
    if ($pins.version -isnot [string] -or $pins.version -cnotmatch $versionPattern -or
        $pins.sourceHash -isnot [string] -or $pins.sourceHash -cnotmatch $hashPattern -or
        $pins.npmDepsHash -isnot [string] -or $pins.npmDepsHash -cnotmatch $hashPattern) {
        throw "Invalid Pi release manifest: $path"
    }
    return $pins
}

function Report-PiUpdateStatus($PinnedVersion) {
    try {
        $latest = [string](Invoke-RestMethod -Uri 'https://registry.npmjs.org/@earendil-works%2fpi-coding-agent/latest' -UseBasicParsing).version
        if ($latest -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$') { throw 'npm returned an invalid Pi version' }
        if ($latest -ne $PinnedVersion) {
            Info "Pi $latest is available but the latest reviewed pin is $PinnedVersion. Windows installs only published reviewed pins."
        }
    } catch {
        Info "Could not check the latest Pi release: $($_.Exception.Message)"
    }
}

function Get-PiSourceDigest($Expected) {
    $match = [regex]::Match($Expected, '^sha256-([A-Za-z0-9+/=]+)$')
    if (-not $match.Success) { throw 'Invalid Pi source hash' }
    try { return [Convert]::FromBase64String($match.Groups[1].Value) } catch { throw 'Invalid Pi source hash' }
}

function Test-PiSourceHash($Stream, $Expected) {
    $Stream.Position = 0
    $actual = [Security.Cryptography.SHA256]::Create().ComputeHash($Stream)
    $Stream.Position = 0
    return [Convert]::ToBase64String($actual) -ceq [Convert]::ToBase64String((Get-PiSourceDigest $Expected))
}

function Test-PiExtensionsRelease($ReleaseDir, $Pins) {
    if (-not (Test-Path -LiteralPath $ReleaseDir -PathType Container)) { return $false }
    $releaseItem = Get-Item -LiteralPath $ReleaseDir -Force
    if (($releaseItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
    $lockPath = Join-Path $ReleaseDir 'package-lock.json'
    $packagePath = Join-Path $ReleaseDir 'package.json'
    if (-not (Test-Path -LiteralPath $lockPath -PathType Leaf) -or -not (Test-Path -LiteralPath $packagePath -PathType Leaf)) { return $false }
    if ((Get-FileSha256 $lockPath) -ne [string]$Pins.releaseId) { return $false }
    try { $manifest = Get-Content -Raw -LiteralPath $packagePath | ConvertFrom-Json } catch { return $false }
    $nodeModules = Join-Path $ReleaseDir 'node_modules'
    foreach ($dependency in $manifest.dependencies.PSObject.Properties) {
        $installedManifest = Join-Path (Join-Path $nodeModules $dependency.Name) 'package.json'
        if (-not (Test-Path -LiteralPath $installedManifest -PathType Leaf)) { return $false }
        try { $installed = Get-Content -Raw -LiteralPath $installedManifest | ConvertFrom-Json } catch { return $false }
        if ([string]$installed.version -ne [string]$dependency.Value) { return $false }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $nodeModules 'pi-web-access\dist\index.js') -PathType Leaf)) { return $false }
    return $true
}

function InstallPiExtensions {
    Info "Installing integrity-locked Pi extensions..."
    if ($script:Dry) { return }

    $pins = Get-PiExtensionsPins
    $source = Join-Path $script:DotfilesDir 'config\shared\ai\pi\extensions'
    $sourceLock = Join-Path $source 'package-lock.json'
    if (-not (Test-Path -LiteralPath $sourceLock -PathType Leaf) -or (Get-FileSha256 $sourceLock) -ne [string]$pins.releaseId) {
        throw "Pi extension package lock does not match release pins"
    }
    foreach ($command in 'node', 'npm') {
        if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { throw "$command command not found for Pi extensions" }
    }
    $nodeVersion = (& node --version 2>$null | Select-Object -Last 1).TrimStart('v')
    if ($LASTEXITCODE -ne 0 -or $nodeVersion -ne [string]$pins.node.version) { throw "Pi extensions require Node $($pins.node.version)" }
    $nodeAbi = (& node -p 'process.versions.modules' 2>$null | Select-Object -Last 1).Trim()
    if ($LASTEXITCODE -ne 0 -or $nodeAbi -ne [string]$pins.node.abi) { throw "Pi extensions require Node ABI $($pins.node.abi)" }

    $root = Join-Path $env:USERPROFILE '.pi\agent\locked-extensions'
    $releases = Join-Path $root 'releases'
    $releaseName = [string]$pins.releaseId
    $release = Join-Path $releases $releaseName
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    $installLock = [IO.File]::Open((Join-Path $root 'install.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try {
        if (Test-Path -LiteralPath $release) {
            if (-not (Test-PiExtensionsRelease $release $pins)) { throw "Pinned Pi extension release is incomplete: $release" }
        } else {
            New-Item -ItemType Directory -Force -Path $releases | Out-Null
            $staging = Join-Path $releases ".staging.$([Guid]::NewGuid().ToString('N'))"
            try {
                New-Item -ItemType Directory -Force -Path $staging | Out-Null
                Copy-Item -LiteralPath (Join-Path $source 'package.json'), $sourceLock -Destination $staging
                $stagedLock = Join-Path $staging 'package-lock.json'
                $lockStream = [IO.File]::Open($stagedLock, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
                try {
                    if ((Get-StreamSha256 $lockStream) -ne [string]$pins.releaseId) { throw "Staged Pi extension package lock mismatch" }
                    Invoke-NativeChecked "Pi extension npm ci failed" { npm ci --prefix $staging --omit=dev --ignore-scripts --legacy-peer-deps }
                } finally { $lockStream.Dispose() }

                if (-not (Test-PiExtensionsRelease $staging $pins)) { throw "Installed Pi extension release verification failed" }
                Move-Item -LiteralPath $staging -Destination $release
            } finally {
                if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction Stop }
            }
        }
        foreach ($obsolete in Get-ChildItem -LiteralPath $releases -Directory -Force) {
            if ($obsolete.Name -ceq $releaseName) { continue }
            if (($obsolete.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                Remove-Item -LiteralPath $obsolete.FullName -Force -ErrorAction Stop
            } else {
                Remove-Item -LiteralPath $obsolete.FullName -Recurse -Force -ErrorAction Stop
            }
        }
    } finally { $installLock.Dispose() }

    $qmdJs = Join-Path $release 'node_modules\@tobilu\qmd\dist\cli\qmd.js'
    if (-not (Test-Path -LiteralPath $qmdJs -PathType Leaf)) { throw "Pinned qmd entry point not found: $qmdJs" }
    $bin = Join-Path $env:LOCALAPPDATA 'dotfiles\pi\bin'
    New-Item -ItemType Directory -Force -Path $bin | Out-Null
    "@echo off`r`nnode `"$qmdJs`" %*" | Set-Content -LiteralPath (Join-Path $bin 'qmd.cmd') -Encoding ascii

    $resolverModules = Join-Path $bin 'node_modules'
    $releaseModules = Join-Path $release 'node_modules'
    $existingResolverModules = Get-Item -LiteralPath $resolverModules -Force -ErrorAction SilentlyContinue
    if ($existingResolverModules) {
        if (($existingResolverModules.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
            throw "Refusing to replace non-link Pi qmd resolver directory: $resolverModules"
        }
        Remove-Item -LiteralPath $resolverModules -Force
    }
    $resolverLinkType = if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) { 'Junction' } else { 'SymbolicLink' }
    New-Item -ItemType $resolverLinkType -Path $resolverModules -Target $releaseModules | Out-Null

    Success "Finished installing integrity-locked Pi extensions"
}

function RepairPiCompactionSteering {
    param([string]$AgentSessionPath)

    if (-not $AgentSessionPath) {
        $piCommand = Get-Command pi -ErrorAction SilentlyContinue
        if (-not $piCommand) { throw "pi command not found for compaction repair" }
        $AgentSessionPath = Join-Path (Split-Path -Parent $piCommand.Source) 'node_modules\@earendil-works\pi-coding-agent\dist\core\agent-session.js'
    }
    if (-not (Test-Path -LiteralPath $AgentSessionPath -PathType Leaf)) {
        throw "Pi agent session runtime not found: $AgentSessionPath"
    }
    if (-not (Get-Command py -ErrorAction SilentlyContinue)) {
        throw "py is required to repair Pi compaction steering"
    }

    $patch = Join-Path $script:DotfilesDir 'scripts\patch_pi_compaction.py'
    Invoke-NativeChecked "Pi compaction steering repair failed" {
        py -3.14 $patch $AgentSessionPath
    }
}

function Get-PiReleaseDigest($ReleaseDir) {
    $root = [IO.Path]::GetFullPath($ReleaseDir).TrimEnd([char[]](92, 47))
    $relativeFiles = [string[]]@(Get-ChildItem -LiteralPath $root -File -Recurse |
        Where-Object Name -ne '.release.sha256' |
        ForEach-Object { $_.FullName.Substring($root.Length + 1) })
    [Array]::Sort($relativeFiles, [StringComparer]::Ordinal)
    $rows = foreach ($relative in $relativeFiles) {
        "$($relative.Replace('\', '/'))`n$(Get-FileSha256 (Join-Path $root $relative))"
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($rows -join "`n"))
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha256.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant() } finally { $sha256.Dispose() }
}

function Test-PiRelease($ReleaseDir, $Version, $Shrinkwrap) {
    $manifest = Join-Path $ReleaseDir 'package.json'
    $lock = Join-Path $ReleaseDir 'npm-shrinkwrap.json'
    $entry = Join-Path $ReleaseDir 'dist\bundle\cli.js'
    $session = Join-Path $ReleaseDir 'dist\core\agent-session.js'
    $digest = Join-Path $ReleaseDir '.release.sha256'
    foreach ($path in $manifest, $lock, $entry, $session, $digest) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    }
    if ((Get-Content -Raw -LiteralPath $lock) -cne $Shrinkwrap) { return $false }
    if ((Get-Content -Raw -LiteralPath $digest).Trim() -cne (Get-PiReleaseDigest $ReleaseDir)) { return $false }
    $sessionContent = Get-Content -Raw -LiteralPath $session
    if (-not $sessionContent.Contains('this._autoCompactionAbortController = undefined;') -or -not $sessionContent.Contains('await this.waitForIdle();')) { return $false }
    try { $json = Get-Content -Raw -LiteralPath $manifest | ConvertFrom-Json } catch { return $false }
    foreach ($dependency in $json.dependencies.PSObject.Properties.Name) {
        if (-not (Test-Path -LiteralPath (Join-Path $ReleaseDir "node_modules\$dependency\package.json") -PathType Leaf)) { return $false }
    }
    return [string]$json.version -ceq $Version
}

function InstallPi {
    param([switch]$Update)
    Info "Installing Pi coding agent..."
    if ($script:Dry) { return }
    $pins = Get-PinnedPiRelease
    $version = $pins.version
    $lockPath = Join-Path $script:DotfilesDir 'packages\pi-agent-npm-shrinkwrap.json'
    $packageHelper = Join-Path $script:DotfilesDir 'scripts\pi_package.py'
    Invoke-NativeChecked 'Pi release and reviewed shrinkwrap do not match' {
        py -3.14 $packageHelper check-lock $lockPath $version
    }
    $shrinkwrap = Get-Content -Raw -LiteralPath $lockPath
    $sourceHash = $pins.sourceHash
    $releaseId = -join ((Get-PiSourceDigest $sourceHash) | ForEach-Object { $_.ToString('x2') })
    $root = Join-Path $env:LOCALAPPDATA 'dotfiles\pi'
    $releases = Join-Path $root 'releases'
    $release = Join-Path $releases "$version-$($releaseId.Substring(0,12))-digest2"
    $bin = Join-Path $root 'bin'
    New-Item -ItemType Directory -Force -Path $releases, $bin | Out-Null
    $guard = [IO.File]::Open((Join-Path $root 'install.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try {
        if (-not (Test-PiRelease $release $version $shrinkwrap)) {
            if (Test-Path -LiteralPath $release) { throw "Pinned Pi release is incomplete: $release" }
            $stage = Join-Path $releases ".staging.$([Guid]::NewGuid().ToString('N'))"
            $archive = Join-Path ([IO.Path]::GetTempPath()) "pi-$([Guid]::NewGuid().ToString('N')).tgz"
            $stream = $null
            try {
                New-Item -ItemType Directory -Force -Path $stage | Out-Null
                Invoke-WebRequest -Uri "https://registry.npmjs.org/@earendil-works/pi-coding-agent/-/pi-coding-agent-$version.tgz" -OutFile $archive -UseBasicParsing
                $stream = [IO.File]::Open($archive, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
                if (-not (Test-PiSourceHash $stream $sourceHash)) { throw 'Pi package checksum mismatch' }
                Invoke-NativeChecked 'Pi package extraction failed' { Expand-WindowsTarArchive $archive $stage }
                $package = Join-Path $stage 'package'
                if (-not (Test-Path -LiteralPath $package)) { throw 'Pi package archive missing package directory' }
                $embeddedLock = Join-Path $package 'npm-shrinkwrap.json'
                # Some upstream releases omit shrinkwrap; the reviewed repository lock remains authoritative.
                if (Test-Path -LiteralPath $embeddedLock) {
                    Invoke-NativeChecked 'Pi embedded npm shrinkwrap mismatch' {
                        py -3.14 $packageHelper compare-locks $embeddedLock $lockPath
                    }
                }
                Copy-Item -LiteralPath $lockPath -Destination $embeddedLock -Force
                $manifestPath = Join-Path $package 'package.json'
                Invoke-NativeChecked 'Failed to prepare Pi package metadata' {
                    py -3.14 $packageHelper strip-dev-dependencies $manifestPath
                }
                Invoke-NativeChecked 'Pi npm ci failed' { npm ci --prefix $package --omit=dev --ignore-scripts }
                if ((Get-Content -Raw -LiteralPath $embeddedLock) -cne $shrinkwrap) { throw 'Pi npm install changed the reviewed shrinkwrap' }
                RepairPiCompactionSteering (Join-Path $package 'dist\core\agent-session.js')
                [IO.File]::WriteAllText((Join-Path $package '.release.sha256'), (Get-PiReleaseDigest $package), [Text.Encoding]::ASCII)
                if (-not (Test-PiRelease $package $version $shrinkwrap)) { throw 'Installed Pi package is incomplete or has wrong version' }
                Move-Item -LiteralPath $package -Destination $release
            } finally {
                if ($stream) { $stream.Dispose() }
                Remove-Item -LiteralPath $archive, $stage -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        if (-not (Test-PiRelease $release $version $shrinkwrap)) { throw 'Installed Pi release verification failed' }
        $launcher = Join-Path $bin 'pi.cmd'
        $launcherTemporary = "$launcher.tmp.$([Guid]::NewGuid().ToString('N'))"
        try {
            "@echo off`r`nnode `"$release\dist\bundle\cli.js`" %*" | Set-Content -LiteralPath $launcherTemporary -Encoding ascii
            Move-Item -LiteralPath $launcherTemporary -Destination $launcher -Force
        } finally { Remove-Item -LiteralPath $launcherTemporary -Force -ErrorAction SilentlyContinue }
        $userPath = Get-UserPath
        $entries = @($userPath -split ';' | Where-Object { $_ -and $_ -ine $bin })
        Set-UserPath ((@($bin) + $entries) -join ';')
        $processEntries = @($env:Path -split ';' | Where-Object { $_ -and $_ -ine $bin })
        $env:Path = (@($bin) + $processEntries) -join ';'
    } finally { $guard.Dispose() }
    if ($Update) { Report-PiUpdateStatus $version }
    Success "Finished installing Pi coding agent $version"
}

function InstallPiLanguageServers {
    Info "Installing Pi language servers..."
    if ($script:Dry) { return }

    $expectedVersion = '5.6.0'
    $needsInstall = $true
    if (Get-Command bash-language-server -ErrorAction SilentlyContinue) {
        $version = & bash-language-server --version 2>$null | Select-Object -Last 1
        $needsInstall = $LASTEXITCODE -ne 0 -or -not $version -or $version.Trim() -ne $expectedVersion
    }

    if ($needsInstall) {
        Invoke-NativeChecked "Pi language-server install failed" {
            npm install --global "bash-language-server@$expectedVersion"
        }
    }
    if (-not (Get-Command shellcheck -ErrorAction SilentlyContinue)) {
        Invoke-Winget "ShellCheck install failed" @('install', '--id', 'koalaman.shellcheck', '--exact')
    }
    Refresh-ProcessPath

    $version = & bash-language-server --version 2>$null | Select-Object -Last 1
    if ($LASTEXITCODE -ne 0 -or -not $version -or $version.Trim() -ne $expectedVersion) {
        throw "bash-language-server $expectedVersion not found after installation"
    }
    if (-not (Get-Command shellcheck -ErrorAction SilentlyContinue)) {
        throw "shellcheck not found after installation"
    }
    Success "Finished installing Pi language servers"
}

function Copy-FileWithRollback($Source, $Destination, $Label, [switch]$KeepBackup) {
    $sourceHash = Get-FileSha256 $Source
    $destinationItem = Get-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
    if ($destinationItem -and $destinationItem.PSIsContainer) {
        throw "Pi config destination is a directory: $Destination"
    }
    $destinationReparse = [bool]($destinationItem -and ($destinationItem.Attributes -band [IO.FileAttributes]::ReparsePoint))
    $destinationHash = if ($destinationItem -and -not $destinationReparse) { Get-FileSha256 $Destination } else { $null }
    $destinationTarget = if ($destinationReparse) { @($destinationItem.Target) -join '|' } else { $null }
    if ($destinationItem -and -not $destinationReparse -and $sourceHash -eq $destinationHash) {
        return
    }

    $temporary = "$Destination.tmp.$([Guid]::NewGuid().ToString('N'))"
    $backup = "$Destination.backup.$([Guid]::NewGuid().ToString('N'))"
    $backedUp = $false
    try {
        Copy-Item -LiteralPath $Source -Destination $temporary -ErrorAction Stop
        if ((Get-FileSha256 $temporary) -ne $sourceHash -or (Get-FileSha256 $Source) -ne $sourceHash) {
            throw "$Label source changed during staging: $Source"
        }
        $currentDestination = Get-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
        $destinationChanged = ([bool]$currentDestination) -ne ([bool]$destinationItem)
        if ($currentDestination -and $destinationItem) {
            $currentReparse = [bool]($currentDestination.Attributes -band [IO.FileAttributes]::ReparsePoint)
            $currentIdentity = if ($currentReparse) { @($currentDestination.Target) -join '|' } else { Get-FileSha256 $Destination }
            $originalIdentity = if ($destinationReparse) { $destinationTarget } else { $destinationHash }
            $destinationChanged = $currentDestination.PSIsContainer -or $currentReparse -ne $destinationReparse -or
                $currentIdentity -ne $originalIdentity
        }
        if ($destinationChanged) { throw "$Label destination changed during staging: $Destination" }
        if ($currentDestination) {
            Move-Item -LiteralPath $Destination -Destination $backup -ErrorAction Stop
            $backedUp = $true
        }
        Move-Item -LiteralPath $temporary -Destination $Destination -ErrorAction Stop
    } catch {
        $operationError = $_
        $recoveryError = $null
        if ($backedUp) {
            $replacement = Get-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
            if ($replacement) {
                $recoveryError = "destination '$Destination' exists; recovery backup: '$backup'"
            } else {
                try {
                    Move-Item -LiteralPath $backup -Destination $Destination -ErrorAction Stop
                    $backedUp = $false
                } catch {
                    $recoveryError = "recovery backup '$backup': $($_.Exception.Message)"
                }
            }
        }
        try {
            if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force -ErrorAction Stop }
        } catch {
            if ($recoveryError) {
                $recoveryError += "; temporary file '$temporary': $($_.Exception.Message)"
            } else {
                $recoveryError = "temporary file '$temporary': $($_.Exception.Message)"
            }
        }
        if ($recoveryError) { throw "$Label failed after '$($operationError.Exception.Message)': $recoveryError" }
        throw $operationError
    }

    if ($backedUp -and $KeepBackup) { Info "Previous $Label retained at $backup" }
    if ($backedUp -and -not $KeepBackup) {
        try {
            Remove-Item -LiteralPath $backup -Force -ErrorAction Stop
        } catch {
            throw "$Label cleanup failed; recovery backup '$backup': $($_.Exception.Message)"
        }
    }
}

function SyncPiConfigs {
    Info "Syncing Pi configuration..."
    if ($script:Dry) { return }

    $seedDir = Join-Path $script:DotfilesDir "config\shared\ai\pi"
    $targetDir = Join-Path $env:USERPROFILE ".pi\agent"
    $baseDir = Join-Path $env:LOCALAPPDATA "dotfiles\pi"
    New-Item -ItemType Directory -Force -Path $targetDir, $baseDir | Out-Null
    $syncLockPath = Join-Path $baseDir 'sync.lock'
    try {
        $syncLock = [IO.File]::Open($syncLockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch {
        throw "Pi config sync lock unavailable '$syncLockPath': $($_.Exception.Message)"
    }

    try {
    foreach ($name in @("settings.json", "keybindings.json", "web-search.json", "mcp.json")) {
        $source = Join-Path $seedDir $name
        $relative = if ($name -eq "web-search.json") {
            "..\web-search.json"
        } else {
            $name
        }
        $target = Join-Path $targetDir $relative
        $base = Join-Path $baseDir $name
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
        foreach ($destination in @($target, $base)) {
            $destinationItem = Get-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue
            if ($destinationItem -and $destinationItem.PSIsContainer) {
                throw "Pi config destination is a directory: $destination"
            }
        }
        $hasTarget = Test-Path -LiteralPath $target
        if (-not $hasTarget -and $name -ne 'settings.json') {
            Copy-FileWithRollback $source $target "Pi $name target copy"
            Copy-FileWithRollback $source $base "Pi $name baseline copy"
            continue
        }

        if (-not (Get-Command py -ErrorAction SilentlyContinue)) {
            throw "py is required to sync Pi configuration"
        }

        $mergeScript = Join-Path $script:DotfilesDir "scripts\seed_merge\pi.py"
        $applySeed = if (-not $hasTarget -or (Get-Item -LiteralPath $source).IsReadOnly) { "-" } else { $source }
        $mergeArgs = @($target, $source, $applySeed, $base)
        if ($name -eq 'settings.json') {
            $mergeArgs += @('--extension-release', (Join-Path $script:DotfilesDir 'packages\pi-extensions-release.json'))
        }
        Invoke-NativeChecked "Pi $name seed comparison failed" {
            py -3.14 $mergeScript @mergeArgs
        }
    }

    $extensionDir = Join-Path $targetDir "extensions"
    New-Item -ItemType Directory -Force -Path $extensionDir | Out-Null
    Copy-FileWithRollback `
        (Join-Path $seedDir 'codex-status.js') `
        (Join-Path $extensionDir 'codex-status.js') 'Pi direct config copy'
    # Retire the old Windows copy without deleting local edits or leaving it discoverable by Pi.
    $legacyFastMode = Join-Path $extensionDir 'fast-mode'
    if (Get-Item -LiteralPath $legacyFastMode -Force -ErrorAction SilentlyContinue) {
        $backup = Join-Path $targetDir "fast-mode.backup.$([guid]::NewGuid().ToString('N'))"
        Move-Item -LiteralPath $legacyFastMode -Destination $backup -ErrorAction Stop
        Info "Retired Pi fast-mode extension; backup: $backup"
    }
    } finally {
        $syncLock.Dispose()
    }
    Success "Finished syncing Pi configuration"
}

function Assert-NoReparsePointPath($Path, $Label) {
    $current = [IO.Path]::GetFullPath($Path)
    while ($current) {
        $item = Get-Item -LiteralPath $current -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "${Label} path contains a reparse point: $current"
        }
        $parent = Split-Path $current -Parent
        if (-not $parent -or $parent -eq $current) { break }
        $current = $parent
    }
}

function Test-DirectoryMatchesSource($Source, $Destination) {
    try {
        if (-not (Test-Path -LiteralPath $Destination -PathType Container)) { return $false }
        $sourceItems = @((Get-Item -LiteralPath $Source -Force)) + @(Get-ChildItem -LiteralPath $Source -Recurse -Force)
        $targetItems = @((Get-Item -LiteralPath $Destination -Force)) + @(Get-ChildItem -LiteralPath $Destination -Recurse -Force)
        $targetReparsePoint = $targetItems | Where-Object {
            $_.Attributes -band [IO.FileAttributes]::ReparsePoint
        } | Select-Object -First 1
        if ($targetReparsePoint -or $targetItems.Count -ne $sourceItems.Count) { return $false }
        for ($sourceIndex = 1; $sourceIndex -lt $sourceItems.Count; $sourceIndex++) {
            $sourceItem = $sourceItems[$sourceIndex]
            $relative = $sourceItem.FullName.Substring($sourceItems[0].FullName.Length + 1)
            $targetItem = Get-Item -LiteralPath (Join-Path $Destination $relative) -Force -ErrorAction Stop
            if ($sourceItem.PSIsContainer -ne $targetItem.PSIsContainer) { return $false }
            if (-not $sourceItem.PSIsContainer -and ($sourceItem.Length -ne $targetItem.Length -or
                    (Get-FileHash -LiteralPath $sourceItem.FullName -Algorithm SHA256).Hash -ne
                    (Get-FileHash -LiteralPath $targetItem.FullName -Algorithm SHA256).Hash)) { return $false }
        }
        return $true
    } catch {
        return $false
    }
}

function Install-DirectoryWithRollback($Source, $Destination, [string[]]$RequiredFiles, $Label, $PreserveBackupRoot = $null) {
    if (-not (Test-Path -LiteralPath $Source -PathType Container)) { throw "Missing ${Label}: $Source" }
    foreach ($required in $RequiredFiles) {
        if (-not (Test-Path -LiteralPath (Join-Path $Source $required) -PathType Leaf)) { throw "${Label} has no ${required}: $Source" }
    }
    $sourceItems = @((Get-Item -LiteralPath $Source -Force)) + @(Get-ChildItem -LiteralPath $Source -Recurse -Force)
    $sourceReparsePoint = $sourceItems | Where-Object {
        $_.Attributes -band [IO.FileAttributes]::ReparsePoint
    } | Select-Object -First 1
    if ($sourceReparsePoint) { throw "${Label} contains a reparse point: $($sourceReparsePoint.FullName)" }

    $parent = Split-Path $Destination -Parent
    Assert-NoReparsePointPath $parent $Label
    if (Test-DirectoryMatchesSource $Source $Destination) { return }

    $name = Split-Path $Destination -Leaf
    $staging = Join-Path $parent ".$name.staging.$([Guid]::NewGuid().ToString('N'))"
    $backup = Join-Path $parent ".$name.backup.$([Guid]::NewGuid().ToString('N'))"
    if ($PreserveBackupRoot) {
        Assert-NoReparsePointPath $Destination $Label
        Assert-NoReparsePointPath $PreserveBackupRoot $Label
        New-Item -ItemType Directory -Force -Path $PreserveBackupRoot | Out-Null
        $backup = Join-Path $PreserveBackupRoot "$name.backup.$([Guid]::NewGuid().ToString('N'))"
    }
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    Assert-NoReparsePointPath $parent $Label
    try {
        Copy-Item -LiteralPath $Source -Destination $staging -Recurse -Force -ErrorAction Stop
        foreach ($required in $RequiredFiles) {
            if (-not (Test-Path -LiteralPath (Join-Path $staging $required) -PathType Leaf)) { throw "Staged ${Label} has no ${required}: $Source" }
        }
        $reparsePoint = Get-ChildItem -LiteralPath $staging -Recurse -Force | Where-Object {
            $_.Attributes -band [IO.FileAttributes]::ReparsePoint
        } | Select-Object -First 1
        if ($reparsePoint) { throw "${Label} contains a reparse point: $($reparsePoint.FullName)" }

        if ($PreserveBackupRoot) { Assert-NoReparsePointPath $Destination $Label }
        if (Test-Path -LiteralPath $Destination) { Move-Item -LiteralPath $Destination -Destination $backup }
        if (Test-Path -LiteralPath $Destination) { throw "${Label} destination reappeared during staging: $Destination" }
        Move-Item -LiteralPath $staging -Destination $Destination
        if (-not (Test-DirectoryMatchesSource $Source $Destination)) { throw "${Label} published directory failed verification: $Destination" }
        if (-not $PreserveBackupRoot -and (Test-Path -LiteralPath $backup)) { Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction Stop }
        if ($PreserveBackupRoot -and (Test-Path -LiteralPath $backup)) { Info "Previous ${Label} saved to $backup" }
    } catch {
        $operationError = $_
        $cleanupError = $null
        try {
            if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction Stop }
            if (Test-Path -LiteralPath $backup) {
                if (Test-Path -LiteralPath $Destination) {
                    throw "destination '$Destination' exists; recovery backup: '$backup'"
                }
                Move-Item -LiteralPath $backup -Destination $Destination -ErrorAction Stop
            }
        } catch {
            $cleanupError = $_.Exception
        }
        if ($cleanupError) { throw "${Label} rollback failed after '$($operationError.Exception.Message)': $($cleanupError.Message)" }
        throw $operationError
    }
}

function Get-AiInstallManifest {
    $path = Join-Path $script:DotfilesDir 'config\shared\ai\install-manifest.json'
    Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
}

function Join-AiManifestPath($Root, $RelativePath) {
    if ($RelativePath -isnot [string] -or $RelativePath -cnotmatch '\A[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*\z' -or
        ($RelativePath -split '/') -contains '.' -or ($RelativePath -split '/') -contains '..') {
        throw "Invalid AI install manifest path: $RelativePath"
    }
    Join-Path $Root $RelativePath
}

function SyncAiInstructions {
    if ($script:Dry) { return }

    $sourceDir = Join-Path $script:DotfilesDir 'config\shared\ai'
    foreach ($spec in (Get-AiInstallManifest).instructions) {
        $source = Join-AiManifestPath $sourceDir $spec.source
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { continue }
        $target = Join-AiManifestPath $env:USERPROFILE $spec.target
        $name = Split-Path $target -Leaf
        New-Item -ItemType Directory -Force -Path (Split-Path $target -Parent) | Out-Null
        Copy-FileWithRollback $source $target "Agent instructions ($name)" -KeepBackup
    }
}

function SyncAiSkills {
    if ($script:Dry) { return }

    $sourceDir = Join-Path $script:DotfilesDir 'config\shared\ai'
    foreach ($spec in (Get-AiInstallManifest).skillSets) {
        $root = Join-AiManifestPath $sourceDir $spec.source
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        $target = Join-AiManifestPath $env:USERPROFILE $spec.target
        if ($spec.backup -isnot [string] -or $spec.backup -cnotmatch '\A[A-Za-z0-9_-]+\z') {
            throw "Invalid AI skill backup name: $($spec.backup)"
        }
        $backup = Join-Path $env:LOCALAPPDATA "dotfiles\skill-backups\$($spec.backup)"
        foreach ($skill in Get-ChildItem -LiteralPath $root -Directory | Where-Object { -not $_.Name.StartsWith('.') }) {
            if (-not (Test-Path -LiteralPath (Join-Path $skill.FullName 'SKILL.md') -PathType Leaf)) { continue }
            Install-DirectoryWithRollback $skill.FullName (Join-Path $target $skill.Name) @('SKILL.md') "Skill ($($skill.Name))" $backup
        }
    }
}

# Install or update agent CLIs.
function InstallAi {
    param([switch]$Update)
    Info "Installing agent CLIs..."
    if ($script:Dry) { return }

    InstallFnm
    InstallPi -Update:$Update
    InstallPiLanguageServers
    InstallPiExtensions
    SyncPiConfigs
    SyncAiInstructions
    SyncAiSkills
    if ($Update) {
        Invoke-NativeChecked "Pi extension reconciliation failed" { pi update --extensions }
    }
    Success "Finished installing agent CLIs"
}

function Get-NeovimCommand {
    # An exact application search can return every copy on PATH.
    $command = Get-Command nvim.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }

    foreach ($path in @(
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\nvim.exe'),
        (Join-Path $env:ProgramFiles 'WinGet\Links\nvim.exe'),
        (Join-Path $env:ProgramFiles 'Neovim\bin\nvim.exe')
    )) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    }

    $wingetPackages = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
    $installed = Get-ChildItem -Path $wingetPackages -Filter nvim.exe -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($installed) { return $installed.FullName }
    return $null
}

function Get-NeovimDataPath($nvim) {
    $output = & $nvim --headless --clean "+lua io.write(vim.fn.stdpath('data'))" "+qa" 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    return (($output -join '').Trim())
}

function Sync-NeovimPlugins {
    Info "Installing or updating Neovim plugins and tools..."
    if ($script:Dry) { return }

    Refresh-ProcessPath
    $nvim = Get-NeovimCommand
    if (-not $nvim) { throw "nvim.exe not found after refreshing PATH; check the WinGet package Neovim.Neovim" }
    $dataPath = Get-NeovimDataPath $nvim
    if (-not $dataPath) { throw "could not determine Neovim data path" }
    $previousSync = $env:DOTFILE_NVIM_SYNC
    $previousCompiler = $env:CC
    try {
        $env:DOTFILE_NVIM_SYNC = '0'
        $probe = (& $nvim --headless "+lua require('config.sync').report_current()" "+qa" 2>&1) -join "`n"
        $probeExitCode = $LASTEXITCODE
        if ($probeExitCode -eq 0 -and $probe.Contains('RAW_NEOVIM_SYNC_CURRENT')) {
            Info "Neovim plugins and tools already current"
            return
        }

        # Tree-sitter defaults to cl.exe on Windows. WinLibs GCC includes the
        # headers and linker needed to build parsers in an ordinary terminal.
        if ([string]::IsNullOrWhiteSpace($previousCompiler)) {
            if (-not (Get-Command gcc.exe -CommandType Application -ErrorAction SilentlyContinue)) {
                throw 'GCC not found for Neovim Tree-sitter; install BrechtSanders.WinLibs.POSIX.UCRT with WinGet or set CC to a working compiler'
            }
            $env:CC = 'gcc'
        }
        $env:DOTFILE_NVIM_SYNC = '1'
        $output = (& $nvim --headless "+lua require('config.sync').restore_runtime(false)" "+qa" 2>&1) -join "`n"
        $exitCode = $LASTEXITCODE
    } finally {
        $env:CC = $previousCompiler
        if ($null -eq $previousSync) {
            Remove-Item Env:DOTFILE_NVIM_SYNC -ErrorAction SilentlyContinue
        } else {
            $env:DOTFILE_NVIM_SYNC = $previousSync
        }
    }
    if ($exitCode -ne 0 -or -not $output.Contains('RAW_NEOVIM_SYNC_OK')) {
        throw "Neovim plugin or tool sync failed: $output"
    }
    if ($output) { Write-Host $output }

    $lazyRoot = Join-Path $dataPath "lazy"
    if (-not (Test-Path -LiteralPath (Join-Path $lazyRoot "lazy.nvim")) -or
        -not (Test-Path -LiteralPath (Join-Path $lazyRoot "snacks.nvim"))) {
        throw "Neovim plugin sync did not install lazy.nvim and snacks.nvim"
    }
}

function Invoke-UpdatedDotfile($CommandName, $Target = '') {
    $scriptPath = Join-Path $script:DotfilesDir 'dotfile.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) { throw "Updated dotfile script not found: $scriptPath" }
    $arguments = @('-NoProfile', '-File', $scriptPath, '-AfterUpdate')
    if ($script:Dry) { $arguments += '-Dry' }
    if ($script:Force) { $arguments += '-Force' }
    if ($script:Quiet) { $arguments += '-Quiet' }
    $arguments += $CommandName
    if ($Target) { $arguments += $Target }

    $previousSentinel = $env:DOTFILE_AFTER_UPDATE
    try {
        $env:DOTFILE_AFTER_UPDATE = '1'
        & (Get-Process -Id $PID).Path @arguments
        $exitCode = $LASTEXITCODE
    } finally {
        if ($null -eq $previousSentinel) {
            Remove-Item Env:DOTFILE_AFTER_UPDATE -ErrorAction SilentlyContinue
        } else {
            $env:DOTFILE_AFTER_UPDATE = $previousSentinel
        }
    }
    if ($exitCode -ne 0) { throw "Updated dotfile process failed with exit code $exitCode" }
}

function Update-Packages($Target = '', [switch]$AfterRepoUpdate) {
    if ($Target -and $Target -ne 'ai') { Fail "Unknown update target: $Target" }
    $aiOnly = $Target -eq 'ai'
    Info $(if ($aiOnly) { "Updating AI tools and configs..." } else { "Updating packages..." })
    if (-not $AfterRepoUpdate) {
        UpdateRepo
        Invoke-UpdatedDotfile 'update' $Target
        return
    }

    $updateFailures = [System.Collections.Generic.List[string]]::new()
    if ($aiOnly) {
        InstallAi -Update
    } else {
        InstallPackages -Update -UpgradeFailures $updateFailures
        try { Sync-RexPackage -Update }
        catch {
            $updateFailures.Add($_.Exception.Message)
            Warn "$($_.Exception.Message); continuing with remaining updates"
        }
        Sync-AnkiAddonSettings -UpdateFailures $updateFailures
        Sync-ObsidianSettings
        InstallFiraCodeNerdFont
        InstallAi -Update
        SetupSymlinks
        Sync-NeovimPlugins
    }
    if (-not $script:Dry -and -not $aiOnly) {
        try { Assert-WindowsHealthy }
        catch {
            if ($updateFailures.Count -eq 0) { throw }
            $updateFailures.Add($_.Exception.Message)
        }
    }
    if ($updateFailures.Count -gt 0) {
        throw "Update completed with failures: $($updateFailures -join '; ')"
    }
    Success $(if ($aiOnly) { "Finished AI update" } else { "Finished updating packages" })
}

# Keep native persistence at a small, mockable boundary. A fake HOME does not
# redirect the Windows User environment registry.
function Get-UserPath { [Environment]::GetEnvironmentVariable('Path', 'User') }
function Set-UserPath($Value) { [Environment]::SetEnvironmentVariable('Path', $Value, 'User') }

function AddToUserPath($dir) {
    Info "Ensuring $dir is on user PATH"
    if ($script:Dry) { return }

    $userPath = Get-UserPath
    $entries = @()
    if ($userPath) { $entries = @($userPath.Split(';') | Where-Object { $_ -ne "" }) }
    if ($entries -contains $dir) {
        Success "$dir already on user PATH"
    } else {
        $newPath = (($entries + $dir) -join ';')
        Set-UserPath $newPath
        Success "Added $dir to user PATH"
    }

    if (-not ($env:Path.Split(';') -contains $dir)) {
        $env:Path = "$env:Path;$dir"
    }
}

function New-LinkSpec($Kind, $Source, $Destination, [bool]$AddToPath = $false) {
    [pscustomobject]@{
        Kind = $Kind
        Source = $Source
        Destination = $Destination
        AddToPath = $AddToPath
    }
}

function Get-WindowsLinkSpecs {
    $configPath = Join-Path $script:DotfilesDir "config\windows"
    $sharedPath = Join-Path $script:DotfilesDir "config\shared"

    # Use $env:USERPROFILE rather than $HOME so test fixtures can override the
    # home directory by setting the env var. PowerShell's $HOME automatic
    # variable is read-only and frozen at session start, so $HOME would always
    # resolve to the real home - leaking test artifacts into ~/Documents etc.
    $userHome = $env:USERPROFILE
    $specs = @()

    # PowerShell profiles (link each file into the target dir).
    $psSource = Join-Path $configPath "Powershell"
    $targets = @(
        "$userHome\Documents\WindowsPowerShell"
        "$userHome\Documents\PowerShell"
    )
    foreach ($target in $targets) {
        Get-ChildItem $psSource -File | ForEach-Object {
            $specs += New-LinkSpec 'File' $_.FullName (Join-Path $target $_.Name)
        }
    }

    # Windows Terminal settings
    $specs += New-LinkSpec 'File' `
        (Join-Path $configPath "Terminal\settings.json") `
        "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"

    # Git config
    $specs += New-LinkSpec 'File' (Join-Path $sharedPath ".gitconfig") "$userHome\.gitconfig"
    $specs += New-LinkSpec 'File' (Join-Path $configPath ".gitconfig") "$userHome\.gitconfig.windows"

    # SSH and GnuPG configs
    $specs += New-LinkSpec 'File' (Join-Path $sharedPath ".ssh\config") "$userHome\.ssh\config"
    $specs += New-LinkSpec 'File' (Join-Path $configPath ".gnupg\gpg-agent.conf") (Join-Path $env:APPDATA "gnupg\gpg-agent.conf")

    # Only link settings that Notepad++ does not rewrite as part of normal startup.
    $notepadSource = Join-Path $configPath "Notepad++"
    $notepadTarget = Join-Path $env:APPDATA "Notepad++"
    foreach ($name in "contextMenu.xml", "shortcuts.xml") {
        $specs += New-LinkSpec 'File' (Join-Path $notepadSource $name) (Join-Path $notepadTarget $name)
    }

    # Neovim settings: keep plugin manager state writable.
    $nvimSource = Join-Path $sharedPath "config\nvim"
    $nvimTarget = "$env:LOCALAPPDATA\nvim"
    $specs += New-LinkSpec 'File' (Join-Path $nvimSource "init.lua") (Join-Path $nvimTarget "init.lua")
    $specs += New-LinkSpec 'Dir' (Join-Path $nvimSource "lua") (Join-Path $nvimTarget "lua")
    $specs += New-LinkSpec 'File' (Join-Path $nvimSource "mason-tools.json") (Join-Path $nvimTarget "mason-tools.json")
    $specs += New-LinkSpec 'File' (Join-Path $nvimSource ".gitignore") (Join-Path $nvimTarget ".gitignore")
    $specs += New-LinkSpec 'File' (Join-Path $nvimSource "stylua.toml") (Join-Path $nvimTarget "stylua.toml")

    # Rex server configuration; keep runtime files and client preferences native.
    foreach ($name in 'init.lua', 'Catppuccin Macchiato.conf') {
        $specs += New-LinkSpec 'File' (Join-Path $script:DotfilesDir "config\rex\$name") (Join-Path $env:APPDATA "rex\$name")
    }

    # Jujutsu config (lives at %APPDATA%\jj\config.toml on Windows)
    $specs += New-LinkSpec 'Dir' (Join-Path $sharedPath "config\jj") "$env:APPDATA\jj"

    # starship prompt config - shared with zsh, read from ~/.config/starship.toml.
    $specs += New-LinkSpec 'File' (Join-Path $sharedPath "config\starship.toml") (Join-Path $userHome ".config\starship.toml")

    # Link the repo-root dotfile.ps1 entry point into a user PATH directory.
    $binDest = "$userHome\.local\bin"
    $specs += New-LinkSpec 'File' (Join-Path $script:DotfilesDir "dotfile.ps1") (Join-Path $binDest "dotfile.ps1") $true

    return $specs
}

function Sync-NotepadPlusPlusConfig {
    Info "Syncing writable Notepad++ configuration and themes..."
    if ($script:Dry) { return }

    $source = Join-Path $script:DotfilesDir 'config\windows\Notepad++'
    $target = Join-Path $env:APPDATA 'Notepad++'
    $config = Join-Path $target 'config.xml'
    if (-not (Test-Path -LiteralPath $config)) {
        New-Item -ItemType Directory -Force -Path $target | Out-Null
        Copy-Item -LiteralPath (Join-Path $source 'config.xml') -Destination $config
    }
    (Get-Item -LiteralPath $config).IsReadOnly = $false

    # Notepad++ upgrades theme XML in place. Migrate our old symlinks and
    # seed missing themes, but leave existing local themes and custom links alone.
    $themeDir = Join-Path $target 'themes'
    foreach ($theme in Get-ChildItem -LiteralPath (Join-Path $source 'themes') -Filter '*.xml' -File -ErrorAction SilentlyContinue) {
        $destination = Join-Path $themeDir $theme.Name
        $installed = Get-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue
        if ($installed -and ($installed.LinkType -ne 'SymbolicLink' -or $installed.Target -ne $theme.FullName)) { continue }

        New-Item -ItemType Directory -Force -Path $themeDir | Out-Null
        Copy-FileWithRollback $theme.FullName $destination 'Notepad++ theme copy'
        (Get-Item -LiteralPath $destination).IsReadOnly = $false
    }
}

function Sync-LazyLock {
    Info "Syncing writable Neovim plugin lock..."
    if ($script:Dry) { return }

    $source = Join-Path $script:DotfilesDir "config\shared\config\nvim\lazy-lock.json"
    $target = Join-Path $env:LOCALAPPDATA "nvim\lazy-lock.json"
    New-Item -ItemType Directory -Force -Path (Split-Path $target -Parent) | Out-Null
    Copy-FileWithRollback $source $target 'Neovim plugin lock copy'
    (Get-Item -LiteralPath $target).IsReadOnly = $false
}

function Sync-RexDesktopAppearance {
    $root = Join-Path $env:LOCALAPPDATA 'Superlogical\Rex'
    $executable = Join-Path $root 'rex.exe'
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) { return }
    Info 'Syncing Windows Rex desktop appearance...'
    if ($script:Dry) { return }

    $source = Join-Path $script:DotfilesDir 'config\windows\Rex'
    $rootSettings = [ordered]@{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $source 'appearance.ini') -Encoding UTF8) {
        if ($line -notmatch '^([a-z_]+) = (.+)$') { throw 'Invalid Rex appearance setting' }
        $rootSettings[$Matches[1]] = $Matches[2]
    }
    # Rex supports inline palettes, so selection and colors can change atomically.
    $palette = @(Get-Content -LiteralPath (Join-Path $source 'catppuccin_macchiato.ini') -Encoding UTF8)
    $paletteSettings = [ordered]@{}
    foreach ($line in $palette) {
        if ($line -match '^([a-z_]+) = (.+)$') { $paletteSettings[$Matches[1]] = $Matches[2] }
    }

    $ini = Join-Path $root 'config.ini'
    Assert-NoReparsePointPath $ini 'Rex desktop config'
    $exists = [IO.File]::Exists($ini)
    $original = ''
    $bom = $false
    if ($exists) {
        $bytes = [IO.File]::ReadAllBytes($ini)
        $snapshot = [IO.MemoryStream]::new($bytes)
        try { $originalHash = Get-StreamSha256 $snapshot } finally { $snapshot.Dispose() }
        $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        $offset = if ($bom) { 3 } else { 0 }
        try { $original = [Text.UTF8Encoding]::new($false, $true).GetString($bytes, $offset, $bytes.Length - $offset) }
        catch { throw "Rex desktop config is not valid UTF-8; leaving '$ini' unchanged" }
    }
    $eol = if ($original.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = [regex]::Split($original, '(\r?\n)')
    $rootPresent = @{}
    $palettePresent = @{}
    $paletteHeader = -1
    $section = ''
    for ($i = 0; $i -lt $lines.Length; $i += 2) {
        if ($lines[$i] -match '^\s*\[([^\]]*)\]') {
            $section = $Matches[1]
            if ($section -eq 'palettes.dotfiles_macchiato') {
                if ($paletteHeader -ge 0) { throw 'Rex desktop config has duplicate Dotfiles palette sections' }
                $paletteHeader = $i
            }
            continue
        }
        if ($lines[$i] -notmatch '^\s*([a-z_]+)\s*=') { continue }
        $key = $Matches[1]
        if ($section -in '', '*' -and $rootSettings.Contains($key)) {
            $rootPresent[$key] = $true
            $lines[$i] = "$key = $($rootSettings[$key])"
        } elseif ($section -eq 'palettes.dotfiles_macchiato' -and $paletteSettings.Contains($key)) {
            $palettePresent[$key] = $true
            $lines[$i] = "$key = $($paletteSettings[$key])"
        }
    }
    if ($paletteHeader -ge 0) {
        foreach ($key in $paletteSettings.Keys) {
            if (-not $palettePresent.ContainsKey($key)) { $lines[$paletteHeader] += "$eol$key = $($paletteSettings[$key])" }
        }
    }
    $missing = @($rootSettings.Keys | Where-Object { -not $rootPresent.ContainsKey($_) } | ForEach-Object { "$_ = $($rootSettings[$_])$eol" })
    $updated = ($missing -join '') + ($lines -join '')
    if ($paletteHeader -lt 0) {
        if ($updated -and -not $updated.EndsWith("`n")) { $updated += $eol }
        $updated += ((@('[palettes.dotfiles_macchiato]') + $palette) -join $eol) + $eol
    }
    if ([string]::Equals($updated, $original, [StringComparison]::Ordinal)) { return }
    $temp = "$ini.tmp.$([Guid]::NewGuid().ToString('N'))"
    try {
        [IO.File]::WriteAllText($temp, $updated, [Text.UTF8Encoding]::new($bom, $true))
        if ($exists) {
            $backup = "$ini.backup.$([Guid]::NewGuid().ToString('N'))"
            Assert-NoReparsePointPath $ini 'Rex desktop config'
            if ((Get-FileSha256 $ini) -ne $originalHash) { throw 'Rex desktop config changed during sync; rerun symlinks once the writer has finished' }
            try {
                [IO.File]::Replace($temp, $ini, $backup)
            } catch {
                $failure = $_
                if ([IO.File]::Exists($backup)) {
                    if (-not [IO.File]::Exists($ini)) {
                        try { [IO.File]::Move($backup, $ini) }
                        catch { throw "Rex config replacement failed ($($failure.Exception.Message)); recover from '$backup': $($_.Exception.Message)" }
                    } else {
                        throw "Rex config replacement failed ($($failure.Exception.Message)); inspect '$ini' and '$backup' before retrying"
                    }
                }
                throw $failure
            }
            try { $backupHash = Get-FileSha256 $backup }
            catch { throw "Rex config was replaced but backup verification failed; inspect '$ini' and '$backup' before retrying: $($_.Exception.Message)" }
            if ($backupHash -ne $originalHash) {
                # Another replacement could overwrite a subsequent edit.
                throw "Concurrent Rex config edit; reconcile '$ini' with recovery copy '$backup' before retrying"
            }
        } else {
            [IO.File]::Move($temp, $ini)
        }
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function Test-WindowsLinksNeedChanges($specs) {
    foreach ($spec in $specs) {
        if (-not (Get-LinkConflict $spec.Source $spec.Destination).AlreadyLinked) { return $true }
    }
    return $false
}

function Set-WindowsLinks($specs) {
    $script:OverwriteAll = $script:Force
    $script:BackupAll = $false
    $script:SkipAll = $false
    foreach ($spec in $specs) {
        LinkPath -source $spec.Source -destination $spec.Destination -isDirectory ($spec.Kind -eq 'Dir')
    }
}

function Get-WindowsUserSid { [Security.Principal.WindowsIdentity]::GetCurrent().User.Value }

function Invoke-ElevatedWindowsLinks {
    # Pass paths as data, not PowerShell literals embedded in executable code.
    $context = @{
        Sid = Get-WindowsUserSid
        ScriptPath = $PSCommandPath
        Repo = $script:DotfilesDir
        UserProfile = $env:USERPROFILE
        AppData = $env:APPDATA
        LocalAppData = $env:LOCALAPPDATA
        Force = [bool]$script:Force
        Quiet = [bool]$script:Quiet
    } | ConvertTo-Json -Compress
    $data = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($context))
    $command = @'
$ErrorActionPreference = 'Stop'
$context = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__CONTEXT__')) | ConvertFrom-Json
if ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne $context.Sid) {
    throw 'Approve elevation using the same Windows account that started dotfile.'
}
$env:DOTFILES_DIR = $context.Repo
$env:USERPROFILE = $context.UserProfile
$env:APPDATA = $context.AppData
$env:LOCALAPPDATA = $context.LocalAppData
. $context.ScriptPath -NoMain -Force:$context.Force -Quiet:$context.Quiet
Set-WindowsLinks @(Get-WindowsLinkSpecs)
exit 0
'@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command.Replace('__CONTEXT__', $data)))
    $arguments = @('-NoProfile', '-EncodedCommand', $encoded)
    # Keep a process-scoped policy selected by the caller (e.g. at bootstrap).
    $processPolicy = Get-ExecutionPolicy -Scope Process
    if ($processPolicy -and $processPolicy -ne 'Undefined') {
        $arguments = @('-ExecutionPolicy', [string]$processPolicy) + $arguments
    }
    Ask 'Approve one Windows elevation prompt for config links. Answer any file conflicts in the new PowerShell window.'
    $exe = (Get-Process -Id $PID).Path
    try {
        $child = Start-Process -FilePath $exe -ArgumentList $arguments -WorkingDirectory $PSHOME -Verb RunAs -Wait -PassThru -ErrorAction Stop
    } catch {
        throw "Could not start elevated config linking: $($_.Exception.Message)"
    }
    if ($child.ExitCode -ne 0) {
        throw 'Elevated config linking did not finish. Retry .\dotfile.ps1 symlinks from the repository, approving elevation under the same account.'
    }
}

function SetupSymlinks {
    Info "Setting up symlinks..."
    $script:SymlinkPrivilegeChecked = $false
    $specs = @(Get-WindowsLinkSpecs)
    if (-not $script:Dry -and -not $NoMain -and (Test-WindowsLinksNeedChanges $specs) -and -not (Test-CanCreateSymlink)) {
        Invoke-ElevatedWindowsLinks
    } else {
        Set-WindowsLinks $specs
    }
    foreach ($spec in $specs) {
        if ($spec.AddToPath) {
            AddToUserPath (Split-Path $spec.Destination -Parent)
        }
    }
    Sync-NotepadPlusPlusConfig
    Sync-LazyLock
    Sync-RexDesktopAppearance
    if (-not $script:Dry) {
        $gpgconf = Join-Path $env:ProgramFiles 'GnuPG\bin\gpgconf.exe'
        if (Test-Path -LiteralPath $gpgconf -PathType Leaf) {
            Invoke-NativeChecked "GPG agent reload failed" { & $gpgconf --reload gpg-agent }
        } elseif (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'GnuPG') -PathType Container) {
            throw "GPG agent reload failed: $gpgconf is missing"
        } else {
            Info 'Skipping GPG agent reload (Gpg4win is not installed)'
        }
    }

    Success "Finished setting up symlinks"
}

function Verify {
    $errors = 0

    Info "Verifying installed tools..."
    foreach ($cmd in Get-RequiredCommands) {
        $found = Get-Command $cmd -ErrorAction SilentlyContinue
        if (-not $found) {
            FailSoft "$cmd not found"
            $errors++
            continue
        }
        if ($cmd -in @('rustc', 'cargo', 'rustfmt', 'clippy-driver')) {
            try {
                & $cmd --version 2>&1 | Out-Null
                if ($LASTEXITCODE -ne 0) { throw 'nonzero exit code' }
            } catch {
                FailSoft "$cmd failed to run (check the Rustup default toolchain)"
                $errors++
                continue
            }
        }
        Success "$cmd found: $($found.Source)"
    }

    Info "Verifying Winget packages..."
    $installedWinget = @{}
    foreach ($id in @(Get-InstalledWingetPackages)) { $installedWinget[[string]$id] = $true }
    foreach ($id in Get-WingetPackages) {
        if ($installedWinget.ContainsKey($id)) {
            Success "Winget package: $id"
        } else {
            FailSoft "Winget package missing: $id"
            $errors++
        }
    }

    try {
        if (Test-RexWingetSource) {
            if (-not (Test-RexPreviewInstalled)) { throw 'Winget package missing: Superlogical.RexServer.Preview' }
            $rex = Get-RexExecutable
            Invoke-NativeChecked 'Rex config check failed' {
                & $rex --autostart=false config check (Join-Path $env:APPDATA 'rex\init.lua')
            }
            Success 'Rex configuration valid'
        }
    } catch { FailSoft $_.Exception.Message; $errors++ }

    Info 'Verifying managed Anki add-ons...'
    try {
        $addons = Get-Content -Raw -LiteralPath (Join-Path $script:DotfilesDir 'config/windows/anki-addons.json') -Encoding UTF8 | ConvertFrom-Json
        foreach ($addon in $addons) {
            try {
                $state = Get-AnkiAddonState $addon
                if (-not $state) { throw (Get-AnkiAddonInstallHint @($addon)) }
                if ($state.Metadata.PSObject.Properties['dotfile_sha256']) { throw "Anki add-on $($addon.id): legacy update lock; rerun dotfile update with Anki closed" }
                if ($state.Metadata.disabled) { throw "Anki add-on $($addon.id): disabled" }
                if ($state.ChangedSettings.Count -gt 0) { throw "Anki add-on $($addon.id): settings drift at $($state.ChangedSettings.Name -join ', ')" }
                Success "Anki add-on: $($addon.name)"
            } catch { FailSoft $_.Exception.Message; $errors++ }
        }
    } catch { FailSoft $_.Exception.Message; $errors++ }

    Info "Verifying PowerShell modules..."
    if (Get-Module -ListAvailable -Name PSReadLine) {
        Success "PowerShell module: PSReadLine"
    } else {
        FailSoft "PowerShell module missing: PSReadLine"
        $errors++
    }

    Info "Verifying managed links..."
    foreach ($file in Get-WindowsLinkSpecs) {
        if (-not (Test-Path -LiteralPath $file.Destination)) {
            FailSoft "$($file.Destination) not found"
            $errors++
            continue
        }
        $item = Get-Item -LiteralPath $file.Destination -Force
        if ($item.Target -eq $file.Source) {
            Success "$($file.Destination) -> $($file.Source)"
        } else {
            FailSoft "$($file.Destination) is not linked to $($file.Source)"
            $errors++
        }
    }

    if ($errors -eq 0) {
        $script:VerifyFailed = $false
        Success "All checks passed!"
    } else {
        $script:VerifyFailed = $true
        FailSoft "$errors issue(s) found"
    }
}

function Doctor {
    Refresh-ProcessPath
    Verify
}

function Assert-WindowsHealthy {
    $callerPath = $env:Path
    try {
        Doctor
    } finally {
        $env:Path = $callerPath
    }
    if ($script:VerifyFailed) { throw "Windows installation verification failed" }
}

function SetupDotfiles([switch]$AfterRepoUpdate) {
    Info "Setting up dotfiles..."
    if (-not $AfterRepoUpdate) {
        UpdateRepo
        Invoke-UpdatedDotfile 'all'
        return
    }

    InstallManagedPackages
    SetupSymlinks
    Sync-NeovimPlugins
    if (-not $script:Dry) { Assert-WindowsHealthy }
    SetupPiAuth
    Success "Done!"
}

function SetupPiAuth {
    Info 'Checking Pi Codex subscription and OpenRouter authentication...'
    if ($script:Dry) { return }
    Refresh-ProcessPath
    Invoke-NativeChecked 'Pi authentication setup incomplete; rerun ./dotfile.ps1 pi-auth in a local terminal' {
        py -3.14 (Join-Path $script:DotfilesDir 'scripts/pi_auth.py')
    }
}

function Setup-RexLan {
    $name = 'Rex-QuanArch-LAN'
    $url = 'http://127.0.0.1:7297'
    Info "Register $name to start the QuanArch SSH tunnel at sign-in and retry every minute. Rex address: $url"
    Warn 'Use only on Windows PCs where all local users are trusted. Other users can access this tunnel or impersonate its HTTP endpoint when it is down. Use private Rex HTTPS on shared PCs.'
    if ($script:Dry) { return }

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $lock = [Threading.Mutex]::new($false, "Global\Dotfiles-Rex-QuanArch-$($identity.User.Value)")
    $owned = $false
    try {
        try { $owned = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (!$owned) { throw 'Another Rex LAN setup is running.' }
        Install-RexLanTask $name $url $identity
    } finally {
        if ($owned) { $lock.ReleaseMutex() }
        $lock.Dispose()
    }
}

function Install-RexLanTask($name, $url, $identity) {
    if (Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue) {
        Warn "Task $name already exists and was left unchanged. Check its status in Task Scheduler."
        return
    }
    if (Get-NetTCPConnection -LocalPort 7297 -State Listen -ErrorAction SilentlyContinue) {
        throw 'TCP port 7297 is already in use. No Rex tunnel was installed.'
    }

    if (![Environment]::Is64BitProcess) { throw 'Run rex-lan from native 64-bit PowerShell.' }
    $ssh = Join-Path ([Environment]::SystemDirectory) 'OpenSSH\ssh.exe'
    $compiler = Join-Path ([Environment]::GetFolderPath('Windows')) 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (!(Test-Path -LiteralPath $compiler -PathType Leaf)) { throw '.NET Framework C# compiler not found.' }
    if (!(Test-Path -LiteralPath $ssh -PathType Leaf)) { throw 'Windows OpenSSH Client is required.' }
    $rex = Join-Path $env:LOCALAPPDATA 'Superlogical\Rex\rex.exe'
    if (!(Test-Path -LiteralPath $rex -PathType Leaf)) { throw 'Install the Windows Rex desktop app before setting up its LAN tunnel.' }
    $probeArgs = '-F NUL -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=5 quando@192.168.1.200 test -S /run/user/1000/rex/server.sock'
    $probe = Start-Process -FilePath $ssh -ArgumentList $probeArgs -NoNewWindow -PassThru
    try {
        if (!$probe.WaitForExit(12000)) {
            try { $probe.Kill() } catch [InvalidOperationException] { if (!$probe.HasExited) { throw } }
            throw 'QuanArch SSH preflight timed out.'
        }
        if ($probe.ExitCode -ne 0) { throw 'QuanArch SSH preflight failed; verify LAN access, host key, login key, and Rex socket.' }
    } finally { $probe.Dispose() }

    # A scheduled executable must not inherit shared profile write permissions.
    $root = [Environment]::GetFolderPath('CommonApplicationData')
    $dir = Join-Path $root "Dotfiles-Rex-QuanArch-$($identity.User.Value)"
    Assert-NoReparsePointPath $dir 'Rex LAN launcher'
    if (Test-Path -LiteralPath $dir) { throw "Launcher directory already exists; inspect it before retrying: $dir" }
    $owners = @($identity.User.Value, 'S-1-5-18', 'S-1-5-32-544')
    $trusted = $owners + 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464' # TrustedInstaller
    # Allow users to create their own directory under ProgramData, but not to
    # replace this directory via DELETE_CHILD or rewrite the parent's ACL.
    $unsafe = [Security.AccessControl.FileSystemRights]'DeleteSubdirectoriesAndFiles, Delete, ChangePermissions, TakeOwnership'
    $parent = $root
    while ($parent) {
        $acl = Get-Acl -LiteralPath $parent
        if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trusted -or
            ($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object {
                $_.AccessControlType -eq 'Allow' -and ($_.FileSystemRights -band $unsafe) -and
                !($_.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -and
                $_.IdentityReference.Value -notin $trusted
            })) { throw "Unsafe Rex launcher parent permissions: $parent" }
        $parent = Split-Path $parent -Parent
    }
    $security = New-Object Security.AccessControl.DirectorySecurity
    $security.SetAccessRuleProtection($true, $false)
    $security.SetOwner($identity.User)
    foreach ($sid in $owners) {
        $rule = New-Object Security.AccessControl.FileSystemAccessRule(
            [Security.Principal.SecurityIdentifier]$sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $security.AddAccessRule($rule)
    }
    if ($PSVersionTable.PSEdition -eq 'Core') {
        [IO.FileSystemAclExtensions]::Create([IO.DirectoryInfo]::new($dir), $security)
    } else {
        [void][IO.Directory]::CreateDirectory($dir, $security)
    }
    Assert-NoReparsePointPath $dir 'Rex LAN launcher'
    $acl = Get-Acl -LiteralPath $dir
    if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $identity.User.Value -or
        !$acl.AreAccessRulesProtected -or ($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
            Where-Object { $_.IdentityReference.Value -notin $owners })) {
        throw "Unexpected permissions on Rex launcher directory: $dir"
    }
    $launcher = Join-Path $dir 'QuanArchTunnel.exe'
    $source = Join-Path $script:DotfilesDir 'config\windows\Rex\QuanArchTunnel.cs'
    try {
        Invoke-NativeChecked 'Rex tunnel launcher compilation failed' {
            & $compiler /nologo /target:winexe /warnaserror+ "/out:$launcher" $source
        }
        $action = New-ScheduledTaskAction -Execute $launcher -WorkingDirectory $dir
        $logon = New-ScheduledTaskTrigger -AtLogOn -User $identity.Name
        $retry = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
        $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) `
            -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        $principal = New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType Interactive -RunLevel Limited
        Register-ScheduledTask -TaskName $name -Action $action -Trigger @($logon, $retry) -Settings $settings `
            -Principal $principal -Description 'Keep the localhost-only Rex connection to QuanArch available over LAN SSH.' | Out-Null
    } catch {
        try {
            if (!(Get-ScheduledTask | Where-Object { $_.Actions.Execute -contains $launcher })) {
                Assert-NoReparsePointPath $launcher 'Rex LAN launcher'
                if (Test-Path -LiteralPath $launcher) { Remove-Item -LiteralPath $launcher }
                if (!(Get-ChildItem -LiteralPath $dir -Force)) { [IO.Directory]::Delete($dir) }
            }
        } catch {
            Warn "Could not clean up the failed Rex LAN setup at ${dir}: $($_.Exception.Message)"
        }
        throw
    }
    Start-ScheduledTask -TaskName $name
    $ready = $false
    $startup = [Diagnostics.Stopwatch]::StartNew()
    while ($startup.Elapsed.TotalSeconds -lt 20) {
        $listeners = @(Get-NetTCPConnection -LocalPort 7297 -State Listen -ErrorAction SilentlyContinue)
        if ($listeners.Count -eq 1 -and $listeners[0].LocalAddress -eq '127.0.0.1') {
            $child = Get-CimInstance Win32_Process -Filter "ProcessId=$($listeners[0].OwningProcess)"
            if ($child.ExecutablePath -eq $ssh) {
                $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($child.ParentProcessId)"
                if ($parent.ExecutablePath -eq $launcher -and $parent.CreationDate -le $child.CreationDate) {
                    $ready = $true
                    break
                }
            }
        }
        Start-Sleep -Milliseconds 250
    }
    if (!$ready) { throw "Task $name is registered and may still be starting. Check it in Task Scheduler, then try $url in Rex." }
    Invoke-NativeChecked "Task $name is registered, but QuanArch Rex could not be reached through the tunnel" {
        & $rex --autostart=false --timeout 5s -S $url server status
    }
    Success "Connected to QuanArch. Add $url in Windows Rex."
}

function ShowUsage {
    Write-Host @"
Usage: dotfile.ps1 [OPTIONS] [COMMAND]

Commands:
  all         Run full setup (default)
  update [ai] Pull and activate published reviewed package pins
              Update only AI tools and configs with update ai
  packages    Install all managed packages only
  upgrade     Upgrade native WinGet packages and Hermes if installed, without pulling the repo
  symlinks    Link managed Windows config files (no package installation)
  doctor      Verify Windows installation
  pi-auth     Set up missing Pi Codex subscription and OpenRouter logins
  rex-lan     Set up the background QuanArch LAN SSH tunnel for Rex

Options:
  -d, --dry     Dry run (no changes made)
  -f, --force   Overwrite existing files without prompting
  -q, --quiet   Hide routine dotfile progress; keep warnings and prompts
               Native subprocess output is unchanged
  -h, --help    Show this help message
"@
}

if (-not $NoMain) {
    if ($AfterUpdate -and $env:DOTFILE_AFTER_UPDATE -ne '1') { Fail "-AfterUpdate is internal and requires the parent updater" }
    if ($Help) { ShowUsage; exit 0 }
    if ($UpdateTarget -and $Command -ne 'update') { Fail "Unexpected argument after ${Command}: $UpdateTarget" }

    switch ($Command) {
        "all"       { SetupDotfiles -AfterRepoUpdate:$AfterUpdate }
        "update"    { Update-Packages $UpdateTarget -AfterRepoUpdate:$AfterUpdate }
        "packages"  { InstallManagedPackages }
        "upgrade"   { UpgradeNativePackages }
        "symlinks"  { SetupSymlinks }
        "doctor"    { Doctor; if ($script:VerifyFailed) { exit 1 } }
        "pi-auth"   { SetupPiAuth }
        "rex-lan"   { Setup-RexLan }
        default     { Fail "Unknown command: $Command" }
    }
}
