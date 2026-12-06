# Symlink behavior tests. Most cover dry-run paths that don't touch the
# filesystem, plus one real symlink creation when privileges allow.

function TestSetup {
    Initialize-TestEnv | Out-Null
    # SetupSymlinks reads tracked sources from the repo and writes into the
    # isolated temp HOME. Pin DotfilesDir to the real repo so source lookups
    # resolve regardless of test-file ordering — other files leave the
    # module-scope $script:DotfilesDir pointing at their own (now-deleted) temp.
    $script:DotfilesDir = $script:RepoDir
}

function TestTeardown {
    Clear-TestEnv
}

function test_windows_terminal_does_not_elevate_every_profile {
    $settings = Get-Content -Raw (Join-Path $script:RepoDir 'config\windows\Terminal\settings.json') | ConvertFrom-Json
    Assert-False ($settings.profiles.defaults.elevate -eq $true) 'Windows Terminal profiles should run unelevated by default'
}

function test_windows_terminal_pastes_with_ctrl_v {
    $settings = Get-Content -Raw (Join-Path $script:RepoDir 'config\windows\Terminal\settings.json') | ConvertFrom-Json
    $pasteBinding = $settings.keybindings | Where-Object id -eq 'User.paste'
    Assert-Equals 'ctrl+v' $pasteBinding.keys
}

function test_windows_neovim_bootstraps_lazy_at_reviewed_lock {
    $lazyConfig = Get-Content -Raw (Join-Path $script:RepoDir 'config/shared/config/nvim/init.lua')
    $lock = Get-Content -Raw (Join-Path $script:RepoDir 'config/shared/config/nvim/lazy-lock.json') | ConvertFrom-Json
    Assert-Contains $lazyConfig 'vim.fn.has("win32") == 1'
    Assert-Contains $lazyConfig 'https://github.com/folke/lazy.nvim.git'
    Assert-Contains $lazyConfig 'lazy-lock.json'
    Assert-Contains $lazyConfig '"checkout", "--force", commit'
    Assert-Contains $lazyConfig 'vim.env.DOTFILE_NVIM_SYNC == "1"'
    Assert-Contains $lazyConfig 'lazy.nvim is missing; run dotfile update'
    Assert-False ($lazyConfig -like '*--branch=stable*') 'lazy.nvim bootstrap should use reviewed commit'
    Assert-Equals '85c7ff3711b730b4030d03144f6db6375044ae82' $lock.'lazy.nvim'.commit
}

function test_windows_neovim_links_mason_tool_pins {
    $destination = Join-Path $env:LOCALAPPDATA 'nvim\mason-tools.json'
    $spec = Get-WindowsLinkSpecs | Where-Object Destination -eq $destination

    Assert-True ([bool]$spec) 'Mason tool pins should be linked into the Windows Neovim config'
    if ($spec) {
        Assert-Equals (Join-Path $script:RepoDir 'config\shared\config\nvim\mason-tools.json') $spec.Source
    }
}

function test_windows_gitconfig_native_ssh_defaults_and_overrides {
    # Real Git, isolated HOME; this tests config consumption, not signing.
    $git = (Get-Command git -CommandType Application -ErrorAction Stop |
        Where-Object { Test-Path -LiteralPath $_.Source -PathType Leaf } |
        Select-Object -First 1).Source
    if (-not $git) { throw 'No existing native Git application found' }
    $saved = @{}
    $names = @('GIT_CONFIG_GLOBAL', 'GIT_CONFIG_SYSTEM', 'GIT_CONFIG_NOSYSTEM', 'GIT_CONFIG_COUNT', 'GIT_CONFIG_PARAMETERS', 'XDG_CONFIG_HOME')
    foreach ($name in $names) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        Remove-Item "Env:$name" -ErrorAction SilentlyContinue
    }
    try {
        $env:GIT_CONFIG_NOSYSTEM = '1'
        $env:GIT_CONFIG_GLOBAL = Join-Path $env:HOME '.gitconfig'
        $env:XDG_CONFIG_HOME = Join-Path $env:HOME '.config'
        Copy-Item (Join-Path $script:RepoDir 'config/shared/.gitconfig') (Join-Path $env:HOME '.gitconfig')
        Copy-Item (Join-Path $script:RepoDir 'config/windows/.gitconfig') (Join-Path $env:HOME '.gitconfig.windows')
        $expected = @{
            'gpg.format' = 'ssh'
            'user.signingkey' = '~/.ssh/id_ed25519.pub'
            'commit.gpgsign' = 'true'
            'tag.gpgsign' = 'true'
            'windows.appendAtomically' = 'false'
        }
        foreach ($key in $expected.Keys) {
            $value = & $git config --global --includes --get $key
            Assert-Equals 0 $LASTEXITCODE
            Assert-Equals $expected[$key] $value
        }
        $value = & $git config --global --includes --path --get user.signingkey
        Assert-Equals 0 $LASTEXITCODE
        Assert-Equals ((Join-Path $env:HOME '.ssh/id_ed25519.pub') -replace '\\', '/') ($value -replace '\\', '/')
        $value = & $git config --global --includes --get gpg.program
        Assert-Equals 1 $LASTEXITCODE
        $local = Join-Path $env:HOME '.gitconfig.local'
        & $git config --file $local user.signingkey '~/.ssh/approved-override.pub'
        Assert-Equals 0 $LASTEXITCODE
        & $git config --file $local windows.appendAtomically true
        Assert-Equals 0 $LASTEXITCODE
        $value = & $git config --global --includes --get user.signingkey
        Assert-Equals 0 $LASTEXITCODE
        Assert-Equals '~/.ssh/approved-override.pub' $value
        $value = & $git config --global --includes --bool --get windows.appendAtomically
        Assert-Equals 0 $LASTEXITCODE
        Assert-Equals 'true' $value
    } finally {
        foreach ($name in $names) {
            [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process')
        }
    }
}

function test_windows_gpg_agent_caches_passphrase_for_eight_hours {
    $oldAppData = $env:APPDATA
    try {
        $env:APPDATA = Join-Path $env:USERPROFILE 'AppData\Roaming'
        $destination = Join-Path $env:APPDATA 'gnupg\gpg-agent.conf'
        $spec = Get-WindowsLinkSpecs | Where-Object Destination -eq $destination

        Assert-True ([bool]$spec) 'GPG agent config should target the Gpg4win home'
        if ($spec) {
            $config = Get-Content -Raw $spec.Source
            Assert-Contains $config 'default-cache-ttl 28800'
            Assert-Contains $config 'max-cache-ttl 86400'
        }
    } finally {
        $env:APPDATA = $oldAppData
    }
}

function test_setupsymlinks_succeeds_when_gpg4win_is_not_installed {
    $oldProgramFiles = $env:ProgramFiles
    $originalSpecs = (Get-Command Get-WindowsLinkSpecs).ScriptBlock
    $originalNotepad = (Get-Command Sync-NotepadPlusPlusConfig).ScriptBlock
    $originalLock = (Get-Command Sync-LazyLock).ScriptBlock
    Set-CommandMock 'Get-WindowsLinkSpecs' { @() }
    Set-CommandMock 'Sync-NotepadPlusPlusConfig' { }
    Set-CommandMock 'Sync-LazyLock' { }
    try {
        $env:ProgramFiles = Join-Path $env:USERPROFILE 'missing-program-files'
        SetupSymlinks
        New-Item -ItemType Directory -Force -Path (Join-Path $env:ProgramFiles 'GnuPG') | Out-Null
        Assert-Throws { SetupSymlinks } 'an incomplete Gpg4win installation must not silently skip reload'
    } finally {
        $env:ProgramFiles = $oldProgramFiles
        Set-Item function:global:Get-WindowsLinkSpecs $originalSpecs
        Set-Item function:global:Sync-NotepadPlusPlusConfig $originalNotepad
        Set-Item function:global:Sync-LazyLock $originalLock
    }
}

function test_setupsymlinks_elevates_once_only_when_needed {
    $NoMain = $false # Exercise the production elevation decision with a mocked child.
    $script:LinkProbeCount = 0
    $script:ElevatedStarts = @()
    $script:PostLinkRuns = 0
    $script:LocalLinks = 0
    $script:LinkMode = 'missing'
    $mocks = @{
        'Get-WindowsLinkSpecs' = {
            New-LinkSpec 'File' (Join-Path $env:USERPROFILE 'source1') (Join-Path $env:USERPROFILE 'target1')
            New-LinkSpec 'File' (Join-Path $env:USERPROFILE 'source2') (Join-Path $env:USERPROFILE 'target2')
        }
        'Get-LinkConflict' = { if ($script:LinkMode -eq 'linked') { @{ AlreadyLinked = $true } } }
        'Test-CanCreateSymlink' = { $script:LinkProbeCount++; $script:LinkMode -eq 'permitted' }
        'New-Symlink' = { $script:LocalLinks++ }
        'Get-WindowsUserSid' = { 'S-1-5-21-1000' }
        'Get-ExecutionPolicy' = { 'RemoteSigned' }
        'Sync-NotepadPlusPlusConfig' = { $script:PostLinkRuns++ }
        'Sync-LazyLock' = { }
        'Sync-RexDesktopAppearance' = { }
        'Start-Process' = {
            param($FilePath, $ArgumentList, $WorkingDirectory, $Verb, [switch]$Wait, [switch]$PassThru, $ErrorAction)
            $script:ElevatedStarts += @{ Verb = $Verb; Wait = $Wait; Arguments = $ArgumentList }
            if ($script:LinkMode -eq 'declined') { throw 'UAC declined' }
            [pscustomobject]@{ ExitCode = 0 }
        }
    }
    $originals = @{}
    $oldProgramFiles = $env:ProgramFiles
    try {
        foreach ($name in $mocks.Keys) {
            $originals[$name] = (Get-Command $name).ScriptBlock
            Set-CommandMock $name $mocks[$name]
        }
        $env:ProgramFiles = Join-Path $env:USERPROFILE 'missing-program-files'
        $script:Dry = $true
        SetupSymlinks
        $script:Dry = $false
        $script:LinkMode = 'linked'
        SetupSymlinks
        Assert-Equals 0 $script:LinkProbeCount 'dry and already-linked runs need no privilege probe'
        Assert-Equals 0 $script:ElevatedStarts.Count

        $script:LinkMode = 'permitted'
        SetupSymlinks
        Assert-Equals 2 $script:LocalLinks 'existing privileges should link in the original shell'
        Assert-Equals 0 $script:ElevatedStarts.Count

        $script:LinkMode = 'missing'
        SetupSymlinks
        Assert-Equals 1 $script:ElevatedStarts.Count 'both links must share one elevated process'
        $start = $script:ElevatedStarts[0]
        Assert-Equals 'RunAs' $start.Verb
        Assert-True $start.Wait 'normal setup must wait for the link stage'
        Assert-True ($start.Arguments -contains 'RemoteSigned') 'preserve a process-scoped policy'
        $payload = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($start.Arguments[-1]))
        Assert-Contains $payload 'Set-WindowsLinks @(Get-WindowsLinkSpecs)'
        Assert-Contains $payload '$context.Sid'
        Assert-Equals 4 $script:PostLinkRuns

        $script:LinkMode = 'declined'
        Assert-Throws { SetupSymlinks } 'declining UAC must stop setup'
        Assert-Equals 2 $script:ElevatedStarts.Count 'do not retry a declined prompt'
        Assert-Equals 4 $script:PostLinkRuns 'do not sync configs after a failed link stage'
    } finally {
        $env:ProgramFiles = $oldProgramFiles
        foreach ($name in $originals.Keys) {
            if ($originals[$name]) { Set-Item "function:global:$name" $originals[$name] }
            else { Clear-CommandMock $name }
        }
    }
}

function test_setupsymlinks_reloads_gpg4win_agent {
    $setup = (Get-Command SetupSymlinks).Definition

    Assert-Contains $setup "Join-Path `$env:ProgramFiles 'GnuPG\bin\gpgconf.exe'"
    Assert-False ($setup -match '(?m)^\s*gpgconf --reload') 'must not reload Git bundled GnuPG from PATH'
}

function test_windows_neovim_links_stable_files_not_whole_directory {
    $env:LOCALAPPDATA = Join-Path $env:USERPROFILE 'AppData\Local'
    $specs = @(Get-WindowsLinkSpecs)
    $nvimRoot = Join-Path $env:LOCALAPPDATA 'nvim'
    $nvimSpecs = @($specs | Where-Object { $_.Destination -like "$nvimRoot*" })

    Assert-False ([bool]($nvimSpecs | Where-Object { $_.Destination -eq $nvimRoot })) 'whole Neovim directory should not be linked'
    Assert-True ([bool]($nvimSpecs | Where-Object { $_.Destination -eq (Join-Path $nvimRoot 'init.lua') })) 'init.lua should be linked'
    Assert-True ([bool]($nvimSpecs | Where-Object { $_.Destination -eq (Join-Path $nvimRoot 'lua') })) 'lua directory should be linked'
    Assert-False ([bool]($nvimSpecs | Where-Object { $_.Destination -eq (Join-Path $nvimRoot 'lazy-lock.json') })) 'runtime-written plugin lock should remain writable'
}

function test_windows_notepadplusplus_links_only_stable_settings {
    $oldAppData = $env:APPDATA
    try {
        $env:APPDATA = Join-Path $env:USERPROFILE 'AppData\Roaming'
        $root = Join-Path $env:APPDATA 'Notepad++'
        $specs = @(Get-WindowsLinkSpecs | Where-Object { $_.Destination -like "$root*" })

        foreach ($name in 'contextMenu.xml', 'shortcuts.xml') {
            $spec = $specs | Where-Object Destination -eq (Join-Path $root $name)
            Assert-True ([bool]$spec) "$name should be linked"
            if ($spec) { Assert-FileExists $spec.Source }
        }
        Assert-False ([bool]($specs | Where-Object { $_.Destination -like "$(Join-Path $root 'themes')*" })) 'runtime-written themes must not be linked'
        Assert-False ([bool]($specs | Where-Object Destination -eq (Join-Path $root 'config.xml'))) 'runtime-written config.xml should remain writable'
        $config = Get-Content -Raw (Join-Path $script:RepoDir 'config\windows\Notepad++\config.xml')
        Assert-False $config.Contains('AppPosition') 'portable config should not pin machine geometry'
        Assert-False $config.Contains('FindWindowPosition') 'portable config should not pin dialog geometry'
        Assert-False $config.Contains('nextUpdateDate') 'portable config should not pin time-derived update state'
    } finally {
        $env:APPDATA = $oldAppData
    }
}

function test_sync_lazy_lock_seeds_writable_file {
    $oldDotfilesDir = $script:DotfilesDir
    try {
        $script:DotfilesDir = Join-Path $env:USERPROFILE 'dotfiles'
        $source = Join-Path $script:DotfilesDir 'config\shared\config\nvim\lazy-lock.json'
        $target = Join-Path $env:LOCALAPPDATA 'nvim\lazy-lock.json'
        New-Item -ItemType Directory -Force -Path (Split-Path $source -Parent), (Split-Path $target -Parent) | Out-Null
        '{"plugin":{"commit":"reviewed"}}' | Set-Content $source
        '{"plugin":{"commit":"stale"}}' | Set-Content $target
        (Get-Item -LiteralPath $target).IsReadOnly = $true

        Sync-LazyLock
        Assert-Contains (Get-Content -Raw $target) 'reviewed'
        Assert-False (Get-Item -LiteralPath $target).IsReadOnly 'seeded lazy-lock.json should be writable'

        '{"plugin":{"commit":"runtime"}}' | Set-Content $target
        Assert-False ([bool](Get-Item $target).LinkType) 'lazy-lock.json should be a regular writable file'
        Assert-Contains (Get-Content -Raw $source) 'reviewed'
        Assert-Contains (Get-Content -Raw $target) 'runtime'
    } finally {
        $script:DotfilesDir = $oldDotfilesDir
    }
}

function test_sync_lazy_lock_preserves_old_file_when_replace_fails {
    $oldDotfilesDir = $script:DotfilesDir
    try {
        $script:DotfilesDir = Join-Path $env:USERPROFILE 'dotfiles'
        $source = Join-Path $script:DotfilesDir 'config\shared\config\nvim\lazy-lock.json'
        $target = Join-Path $env:LOCALAPPDATA 'nvim\lazy-lock.json'
        New-Item -ItemType Directory -Force -Path (Split-Path $source -Parent), (Split-Path $target -Parent) | Out-Null
        '{"plugin":{"commit":"reviewed"}}' | Set-Content $source
        '{"plugin":{"commit":"old"}}' | Set-Content $target
        Set-CommandMock 'Move-Item' { throw 'replace failed' }

        Assert-Throws { Sync-LazyLock } 'replacement failure should surface'
        Assert-Contains (Get-Content -Raw $target) 'old'
    } finally {
        Clear-CommandMock 'Move-Item'
        $script:DotfilesDir = $oldDotfilesDir
    }
}

function test_sync_notepadplusplus_config_seeds_writable_settings {
    $oldAppData = $env:APPDATA
    $oldDotfilesDir = $script:DotfilesDir
    try {
        $env:APPDATA = Join-Path $env:USERPROFILE 'AppData\Roaming'
        $script:DotfilesDir = Join-Path $env:USERPROFILE 'dotfiles'
        $source = Join-Path $script:DotfilesDir 'config\windows\Notepad++\config.xml'
        New-Item -ItemType Directory -Force -Path (Split-Path $source -Parent) | Out-Null
        '<NotepadPlus><GUIConfigs /></NotepadPlus>' | Set-Content $source

        Sync-NotepadPlusPlusConfig

        $target = Join-Path $env:APPDATA 'Notepad++\config.xml'
        Assert-FileExists $target
        Assert-Contains (Get-Content -Raw $target) '<GUIConfigs />'
        Assert-False ([bool](Get-Item $target).LinkType) 'Notepad++ config should be a regular file'
        Assert-False (Get-Item $target).IsReadOnly 'Notepad++ config should be writable'
    } finally {
        $script:DotfilesDir = $oldDotfilesDir
        $env:APPDATA = $oldAppData
    }
}

function test_sync_notepadplusplus_themes_seeds_and_preserves_writable_copies {
    $oldDotfilesDir = $script:DotfilesDir
    try {
        $script:DotfilesDir = Join-Path $env:USERPROFILE 'dotfiles'
        $source = Join-Path $script:DotfilesDir 'config\windows\Notepad++'
        $theme = Join-Path $source 'themes\catppuccin-macchiato.xml'
        $target = Join-Path $env:APPDATA 'Notepad++\themes\catppuccin-macchiato.xml'
        New-Item -ItemType Directory -Force -Path (Split-Path $theme -Parent) | Out-Null
        '<NotepadPlus />' | Set-Content (Join-Path $source 'config.xml')
        '<Theme>tracked</Theme>' | Set-Content $theme

        Sync-NotepadPlusPlusConfig
        $item = Get-Item -LiteralPath $target
        Assert-False ([bool]$item.LinkType) 'theme must be a regular file'
        Assert-False $item.IsReadOnly 'theme must be writable'
        Assert-Equals '<Theme>tracked</Theme>' (Get-Content -LiteralPath $target)

        '<Theme>local edits</Theme>' | Set-Content $target
        Sync-NotepadPlusPlusConfig
        Assert-Equals '<Theme>local edits</Theme>' (Get-Content -LiteralPath $target)
        Assert-Equals '<Theme>tracked</Theme>' (Get-Content -LiteralPath $theme)
    } finally {
        $script:DotfilesDir = $oldDotfilesDir
    }
}

function test_sync_notepadplusplus_migrates_legacy_theme_symlink {
    if (Try-Skip-If-No-Symlink-Privilege) { return }
    $oldDotfilesDir = $script:DotfilesDir
    try {
        $script:DotfilesDir = Join-Path $env:USERPROFILE 'dotfiles'
        $source = Join-Path $script:DotfilesDir 'config\windows\Notepad++'
        $theme = Join-Path $source 'themes\catppuccin-macchiato.xml'
        $target = Join-Path $env:APPDATA 'Notepad++\themes\catppuccin-macchiato.xml'
        New-Item -ItemType Directory -Force -Path (Split-Path $theme -Parent), (Split-Path $target -Parent) | Out-Null
        '<NotepadPlus />' | Set-Content (Join-Path $source 'config.xml')
        '<Theme>runtime-upgraded</Theme>' | Set-Content $theme
        New-Item -ItemType SymbolicLink -Path $target -Target $theme | Out-Null

        Sync-NotepadPlusPlusConfig
        Assert-False ([bool](Get-Item -LiteralPath $target).LinkType) 'legacy link must be replaced by a local copy'
        Assert-Equals '<Theme>runtime-upgraded</Theme>' (Get-Content -LiteralPath $target)
        Assert-Equals '<Theme>runtime-upgraded</Theme>' (Get-Content -LiteralPath $theme)
    } finally {
        $script:DotfilesDir = $oldDotfilesDir
    }
}

function test_linkpath_file_dry_run_does_not_create_destination {
    $script:Dry = $true
    $src = Join-Path $env:USERPROFILE 'src.txt'
    $dst = Join-Path $env:USERPROFILE 'dst.txt'
    'hello' | Set-Content -LiteralPath $src

    LinkPath $src $dst

    Assert-False (Test-Path -LiteralPath $dst) 'dst should not exist in dry run'
}

function test_linkpath_file_creates_missing_parent_directory {
    $src = Join-Path $env:USERPROFILE 'src.txt'
    $dst = Join-Path $env:USERPROFILE 'missing\parent\dst.txt'
    'hello' | Set-Content -LiteralPath $src

    try {
        LinkPath $src $dst
    } catch {
        if ($_.Exception.Message -match 'privilege|Administrator') {
            Skip-Test 'symlink privilege unavailable'
            return
        }
        throw
    }

    $item = Get-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue
    Assert-True ($item -and $item.LinkType -eq 'SymbolicLink') 'dst should be a symlink when parent was missing'
}

function test_global_agents_file_is_not_linked_on_windows {
    $sources = @(Get-WindowsLinkSpecs | ForEach-Object Source)

    Assert-False (($sources -join "`n") -match 'ai[\\/]AGENTS\.md') 'global AGENTS.md should not be linked on Windows'
}

function test_linkpath_skip_all_preserves_existing_directory {
    $source = Join-Path $env:USERPROFILE 'source'
    $destination = Join-Path $env:USERPROFILE 'destination'
    New-Item -ItemType Directory -Force -Path $source, $destination | Out-Null
    'keep' | Set-Content -LiteralPath (Join-Path $destination 'sentinel.txt')
    $script:SkipAll = $true

    LinkPath $source $destination $true

    Assert-FileExists (Join-Path $destination 'sentinel.txt') 'SkipAll should preserve conflicting directory contents'
    Assert-False (Test-Path -LiteralPath "$destination.bak") 'SkipAll should not create a directory backup'
}

function test_linkpath_skips_when_already_linked {
    $src = Join-Path $env:USERPROFILE 'src.txt'
    $dst = Join-Path $env:USERPROFILE 'dst.txt'
    'hello' | Set-Content -LiteralPath $src

    try {
        New-Item -ItemType SymbolicLink -Path $dst -Target $src | Out-Null
    } catch {
        Skip-Test 'symlink privilege unavailable'
        return
    }

    # Re-linking should be a no-op — existing link's Target matches source.
    LinkPath $src $dst

    $item = Get-Item -LiteralPath $dst -Force
    Assert-Equals $src $item.Target
}
