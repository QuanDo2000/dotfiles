# Windows AI tool installer tests.

function TestSetup {
    Initialize-TestEnv | Out-Null
    $script:DotfilesDir = $script:RepoDir
    $script:OriginalAddToUserPath = (Get-Command AddToUserPath).ScriptBlock
    $script:OriginalTestPiSourceHash = (Get-Command Test-PiSourceHash).ScriptBlock
    $script:OriginalGetFileSha256 = (Get-Command Get-FileSha256).ScriptBlock
    $windowsTarExpander = Get-Command Expand-WindowsTarArchive -ErrorAction SilentlyContinue
    $script:OriginalExpandWindowsTarArchive = if ($windowsTarExpander) { $windowsTarExpander.ScriptBlock } else { $null }
    Set-CommandMock 'RepairPiCompactionSteering' {}
    # Exercise the shared helper with the Python on the test host, not WinGet's pinned minor.
    Set-CommandMock 'py' {
        $pythonArgs = $args[1..($args.Count - 1)]
        if ($env:OS -eq 'Windows_NT') { & py.exe -3 @pythonArgs }
        else { & python3 @pythonArgs }
    }
}

function TestTeardown {
    foreach ($command in 'npm', 'npx', 'pi', 'py', 'Get-Command', 'Get-FileHash', 'Get-Process', 'New-Item', 'Copy-Item', 'Expand-Archive', 'Move-Item', 'Start-Process', 'Stop-Process', 'Wait-Process', 'irm', 'Invoke-RestMethod', 'Invoke-WebRequest', 'tar', 'bash-language-server', 'shellcheck', 'RepairPiCompactionSteering') {
        Clear-CommandMock $command
    }
    Set-FunctionMock 'AddToUserPath' $script:OriginalAddToUserPath
    Set-FunctionMock 'Test-PiSourceHash' $script:OriginalTestPiSourceHash
    Set-FunctionMock 'Get-FileSha256' $script:OriginalGetFileSha256
    if ($script:OriginalExpandWindowsTarArchive) { Set-FunctionMock 'Expand-WindowsTarArchive' $script:OriginalExpandWindowsTarArchive }
    Remove-Variable -Name PiInstalled -Scope Script -ErrorAction SilentlyContinue
    Clear-TestEnv
}

function Get-TestSha256($Text) {
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha256.Dispose()
    }
}

function test_install_directory_rejects_reparse_point_parent {
    if (Try-Skip-If-No-Symlink-Privilege) { return }
    $source = Join-Path $script:_TestTmp.FullName 'source-extension'
    $external = Join-Path $script:_TestTmp.FullName 'external-parent'
    $linkedParent = Join-Path $script:_TestTmp.FullName 'linked-parent'
    New-Item -ItemType Directory -Force -Path $source, $external | Out-Null
    'runtime' | Set-Content (Join-Path $source 'index.ts')
    New-Item -ItemType SymbolicLink -Path $linkedParent -Target $external | Out-Null

    Assert-Throws {
        Install-DirectoryWithRollback $source (Join-Path $linkedParent 'autoresearch') @('index.ts') 'Pi autoresearch extension'
    } 'reparse-point destination parent should fail closed'
    Assert-Equals 0 @(Get-ChildItem -LiteralPath $external -Force).Count
}

function test_install_directory_preserves_concurrent_destination_and_backup {
    $source = Join-Path $script:_TestTmp.FullName 'source-extension'
    $target = Join-Path $script:_TestTmp.FullName 'autoresearch'
    New-Item -ItemType Directory -Force -Path $source, $target | Out-Null
    'new' | Set-Content (Join-Path $source 'index.ts')
    'old' | Set-Content (Join-Path $target 'index.ts')
    Set-CommandMock 'Move-Item' {
        param($LiteralPath, $Destination, [switch]$Force, $ErrorAction)
        $concurrentTarget = [string]$LiteralPath
        if ($null -eq $ErrorAction) {
            Microsoft.PowerShell.Management\Move-Item -LiteralPath $LiteralPath -Destination $Destination -Force:$Force
        } else {
            Microsoft.PowerShell.Management\Move-Item -LiteralPath $LiteralPath -Destination $Destination -Force:$Force -ErrorAction $ErrorAction
        }
        New-Item -ItemType Directory -Force -Path $concurrentTarget | Out-Null
        'concurrent' | Set-Content (Join-Path $concurrentTarget 'concurrent.txt')
    }

    Assert-Throws {
        Install-DirectoryWithRollback $source $target @('index.ts') 'Pi autoresearch extension'
    } 'concurrent destination recreation should fail closed'
    if (-not (Test-Path -LiteralPath (Join-Path $target 'concurrent.txt'))) {
        throw 'concurrent destination missing'
    }
    Assert-Contains (Get-Content -Raw (Join-Path $target 'concurrent.txt')) 'concurrent'
    $backups = @(Get-ChildItem -LiteralPath (Split-Path $target -Parent) -Filter '.autoresearch.backup.*' -Directory -Force)
    Assert-Equals 1 $backups.Count
    if ($backups.Count -eq 1) { Assert-Contains (Get-Content -Raw (Join-Path $backups[0].FullName 'index.ts')) 'old' }
}

function test_ai_installers_do_not_expose_unused_update_switches {
    foreach ($name in 'InstallPiLanguageServers') {
        Assert-False ((Get-Command $name).Parameters.ContainsKey('Update')) "$name should not expose an unused update switch"
    }
}

function test_installpilanguageservers_installs_pinned_npm_servers {
    $script:LspInstalled = $false
    $script:NpmCalls = @()
    Set-CommandMock 'bash-language-server' {
        if ($script:LspInstalled) { '5.6.0' } else { '0.0.0' }
        $global:LASTEXITCODE = 0
    }
    Set-CommandMock 'npm' {
        $script:NpmCalls += ,($args -join ' ')
        $script:LspInstalled = $true
        $global:LASTEXITCODE = 0
    }
    Set-CommandMock 'shellcheck' { $global:LASTEXITCODE = 0 }

    InstallPiLanguageServers

    $install = $script:NpmCalls -join "`n"
    Assert-Contains $install 'install --global'
    Assert-Contains $install 'bash-language-server@5.6.0'
}

function test_installpilanguageservers_skips_current_pinned_servers {
    $script:NpmCalls = @()
    Set-CommandMock 'bash-language-server' { '5.6.0'; $global:LASTEXITCODE = 0 }
    Set-CommandMock 'shellcheck' { $global:LASTEXITCODE = 0 }
    Set-CommandMock 'npm' { $script:NpmCalls += ,($args -join ' '); $global:LASTEXITCODE = 0 }

    InstallPiLanguageServers

    Assert-Equals 0 $script:NpmCalls.Count 'current pinned language servers should not be reinstalled'
}

function Write-TestPatchedPiSession($Path) {
    "this._autoCompactionAbortController = undefined;`nawait this.waitForIdle();" | Set-Content -LiteralPath $Path
}

function Assert-PiVerifiedInstall([switch]$WithoutEmbeddedLock, [switch]$MismatchedEmbeddedLock) {
    $version = (Get-PinnedPiRelease).version
    $script:NpmArgs = ''
    Set-CommandMock 'Invoke-WebRequest' { param($Uri, $OutFile) [IO.File]::WriteAllText($OutFile, 'archive') }
    Set-FunctionMock 'Test-PiSourceHash' { $true }
    Set-FunctionMock 'Expand-WindowsTarArchive' {
        param($Archive, $Destination)
        $package = Join-Path $Destination 'package'
        New-Item -ItemType Directory -Force -Path (Join-Path $package 'dist\core'), (Join-Path $package 'dist\bundle') | Out-Null
        if (-not $WithoutEmbeddedLock) {
            Copy-Item (Join-Path $script:RepoDir 'packages\pi-agent-npm-shrinkwrap.json') (Join-Path $package 'npm-shrinkwrap.json')
            if ($MismatchedEmbeddedLock) {
                '{"version":"0.0.0"}' | Set-Content (Join-Path $package 'npm-shrinkwrap.json')
            }
        }
        "{`"version`":`"$version`",`"devDependencies`":{`"typescript`":`"1.0.0`"}}" | Set-Content (Join-Path $package 'package.json')
        'entry' | Set-Content (Join-Path $package 'dist\bundle\cli.js')
        Write-TestPatchedPiSession (Join-Path $package 'dist\core\agent-session.js')
        $global:LASTEXITCODE = 0
    }
    Set-CommandMock 'npm' {
        $script:NpmArgs = $args -join ' '
        $prefix = $args[[Array]::IndexOf($args, '--prefix') + 1]
        $script:NpmSawDevDependencies = [bool]((Get-Content -Raw (Join-Path $prefix 'package.json') | ConvertFrom-Json).devDependencies)
        Assert-Equals (Get-Content -Raw (Join-Path $script:RepoDir 'packages\pi-agent-npm-shrinkwrap.json')) (Get-Content -Raw (Join-Path $prefix 'npm-shrinkwrap.json')) 'npm ci must receive the reviewed lock'
        $global:LASTEXITCODE = 0
    }

    if ($MismatchedEmbeddedLock) {
        Assert-Throws { InstallPi } 'embedded lock disagreement must still block installation'
        Assert-Equals '' $script:NpmArgs 'npm must not run after lock disagreement'
        Assert-False (Test-Path (Join-Path $env:LOCALAPPDATA 'dotfiles\pi\bin\pi.cmd')) 'failed install must not publish a launcher'
        return
    }
    $bin = Join-Path $env:LOCALAPPDATA 'dotfiles\pi\bin'
    Set-UserPath "C:\existing;$bin;C:\other;$bin"
    InstallPi

    Assert-Equals "$bin;C:\existing;C:\other" (Get-UserPath)
    Assert-Contains $script:NpmArgs 'ci --prefix'
    Assert-Contains $script:NpmArgs '--omit=dev --ignore-scripts'
    Assert-False $script:NpmSawDevDependencies 'npm ci manifest must match production-only reviewed shrinkwrap'
    $launcher = Join-Path $env:LOCALAPPDATA 'dotfiles\pi\bin\pi.cmd'
    Assert-FileExists $launcher
    Assert-Contains (Get-Content -Raw -LiteralPath $launcher) 'dist\bundle\cli.js'
    Assert-Equals (Split-Path $launcher -Parent) (($env:Path -split ';')[0])
}

function test_installpi_installs_verified_versioned_release {
    Assert-PiVerifiedInstall
}

function test_installpi_accepts_archive_without_embedded_lock {
    Assert-PiVerifiedInstall -WithoutEmbeddedLock
}

function test_installpi_rejects_mismatched_embedded_lock {
    Assert-PiVerifiedInstall -MismatchedEmbeddedLock
}

function test_installpi_verifies_cached_release_and_rejects_tamper {
    $pins = Get-PinnedPiRelease
    $version = $pins.version
    $root = Join-Path $env:LOCALAPPDATA 'dotfiles\pi'
    $releaseId = -join ((Get-PiSourceDigest $pins.sourceHash) | ForEach-Object { $_.ToString('x2') })
    $release = Join-Path $root "releases\$version-$($releaseId.Substring(0, 12))-digest2"
    New-Item -ItemType Directory -Force -Path (Join-Path $release 'dist\core'), (Join-Path $release 'dist\bundle') | Out-Null
    Copy-Item (Join-Path $script:RepoDir 'packages\pi-agent-npm-shrinkwrap.json') (Join-Path $release 'npm-shrinkwrap.json')
    "{`"version`":`"$version`"}" | Set-Content (Join-Path $release 'package.json')
    'entry' | Set-Content (Join-Path $release 'dist\bundle\cli.js')
    Write-TestPatchedPiSession (Join-Path $release 'dist\core\agent-session.js')
    (Get-PiReleaseDigest $release) | Set-Content (Join-Path $release '.release.sha256') -NoNewline
    InstallPi
    'tampered' | Set-Content (Join-Path $release 'dist\bundle\cli.js')
    Assert-Throws { InstallPi } 'cached content tamper must be rejected'
}

function test_getpinnedpirelease_rejects_invalid_json_or_hash {
    $script:DotfilesDir = Join-Path $script:_TestTmp.FullName 'invalid-pi-release'
    New-Item -ItemType Directory -Force -Path (Join-Path $script:DotfilesDir 'packages') | Out-Null
    $path = Join-Path $script:DotfilesDir 'packages\pi-agent-release.json'
    '{"version":"0.84.2"' | Set-Content -LiteralPath $path
    Assert-Throws { Get-PinnedPiRelease } 'invalid release JSON must fail closed'
    '{"version":"0.84.2","sourceHash":"sha256-invalid"}' | Set-Content -LiteralPath $path
    Assert-Throws { Get-PinnedPiRelease } 'invalid release hash must fail closed'
}

function test_installpi_rejects_lock_version_different_from_manifest {
    $script:DotfilesDir = Join-Path $script:_TestTmp.FullName 'mismatched-pi-release'
    $packages = Join-Path $script:DotfilesDir 'packages'
    $scripts = Join-Path $script:DotfilesDir 'scripts'
    New-Item -ItemType Directory -Force -Path $packages, $scripts | Out-Null
    Copy-Item (Join-Path $script:RepoDir 'packages\pi-agent-release.json') $packages
    Copy-Item (Join-Path $script:RepoDir 'scripts\pi_package.py') $scripts
    '{"version":"0.0.0","name":"@earendil-works/pi-coding-agent","packages":{"":{"version":"0.0.0","name":"@earendil-works/pi-coding-agent"}}}' |
        Set-Content -LiteralPath (Join-Path $packages 'pi-agent-npm-shrinkwrap.json')
    Assert-Throws { InstallPi } 'mismatched release and lock must fail closed'
    Assert-False (Test-Path (Join-Path $env:LOCALAPPDATA 'dotfiles\pi')) 'must stop before staging the install'
}

function test_dotfile_script_is_ascii_for_windows_powershell {
    $nonAscii = @([IO.File]::ReadAllBytes($script:DotfileScript) | Where-Object { $_ -gt 127 })
    Assert-Equals 0 $nonAscii.Count 'Windows PowerShell 5.1 reads UTF-8 without BOM as ANSI'
}

function test_getfilesha256_runs_without_getfilehash_in_windows_powershell {
    $windowsPowerShell = Get-Command powershell.exe -ErrorAction SilentlyContinue
    if (-not $windowsPowerShell) { Skip-Test 'Windows PowerShell unavailable'; return }
    $fixture = Join-Path $script:_TestTmp.FullName 'hash-fixture'
    [IO.File]::WriteAllText($fixture, 'hash', [Text.Encoding]::ASCII)
    $expected = Get-TestSha256 'hash'
    $escapedScript = $script:DotfileScript.Replace("'", "''")
    $escapedFixture = $fixture.Replace("'", "''")
    $probe = ". '$escapedScript' -NoMain; `$env:PATH = `$env:SystemRoot + '\System32'; if ((Get-FileSha256 '$escapedFixture') -ne '$expected') { exit 1 }; 'hash-ok'"

    $output = & $windowsPowerShell.Source -NoProfile -NonInteractive -Command $probe 2>&1 | Out-String

    Assert-Contains $output 'hash-ok'
}

function test_pireleasedigest_matches_windows_powershell {
    $windowsPowerShell = Get-Command powershell.exe -ErrorAction SilentlyContinue
    if (-not $windowsPowerShell) { Skip-Test 'Windows PowerShell unavailable'; return }
    $fixture = Join-Path $script:_TestTmp.FullName 'pi-digest-fixture'
    New-Item -ItemType Directory -Force -Path $fixture | Out-Null
    [IO.File]::WriteAllText((Join-Path $fixture 'a-b'), 'hyphen', [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText((Join-Path $fixture 'ab'), 'plain', [Text.Encoding]::ASCII)
    $expected = Get-PiReleaseDigest $fixture
    $escapedScript = $script:DotfileScript.Replace("'", "''")
    $escapedFixture = $fixture.Replace("'", "''")
    $probe = ". '$escapedScript' -NoMain; Get-PiReleaseDigest '$escapedFixture'"

    $actual = (& $windowsPowerShell.Source -NoProfile -NonInteractive -Command $probe | Select-Object -Last 1).Trim()

    Assert-Equals $expected $actual 'Pi release digest must not depend on the PowerShell runtime'
}

function test_getpinnedpirelease_runs_in_windows_powershell {
    $windowsPowerShell = Get-Command powershell.exe -ErrorAction SilentlyContinue
    if (-not $windowsPowerShell) { Skip-Test 'Windows PowerShell unavailable'; return }
    $escapedScript = $script:DotfileScript.Replace("'", "''")
    $probe = ". '$escapedScript' -NoMain; if ((Get-PinnedPiRelease).version -notmatch '^\d+\.\d+\.\d+') { exit 1 }"

    $oldDotfilesDir = $env:DOTFILES_DIR
    try {
        $env:DOTFILES_DIR = $script:RepoDir
        & $windowsPowerShell.Source -NoProfile -NonInteractive -Command $probe
        Assert-Equals 0 $LASTEXITCODE
    } finally {
        if ($null -eq $oldDotfilesDir) { Remove-Item Env:DOTFILES_DIR -ErrorAction SilentlyContinue } else { $env:DOTFILES_DIR = $oldDotfilesDir }
    }
}

function test_reportpiupdatestatus_explains_unpublished_latest_release {
    Set-CommandMock 'Invoke-RestMethod' { [pscustomobject]@{ version = '9.9.9' } }

    $output = Report-PiUpdateStatus '1.2.3' 6>&1 | Out-String

    Assert-Contains $output 'Pi 9.9.9 is available but the latest reviewed pin is 1.2.3'
    Assert-Contains $output 'Windows installs only published reviewed pins'
}

function test_installpi_source_checksum_fails_before_install {
    Set-CommandMock 'Invoke-WebRequest' { param($Uri, $OutFile) [IO.File]::WriteAllText($OutFile, 'bad') }
    Set-FunctionMock 'Test-PiSourceHash' { $false }
    Set-CommandMock 'npm' { throw 'npm must not run after checksum mismatch' }
    Assert-Throws { InstallPi } 'checksum mismatch must fail before npm'
}

function test_pi_release_validation_requires_version_and_entry {
    $dir = Join-Path $script:_TestTmp.FullName 'pi-release'
    New-Item -ItemType Directory -Force -Path (Join-Path $dir 'dist\core'), (Join-Path $dir 'dist\bundle') | Out-Null
    $version = (Get-PinnedPiRelease).version
    $lock = Get-Content -Raw (Join-Path $script:RepoDir 'packages\pi-agent-npm-shrinkwrap.json')
    Copy-Item (Join-Path $script:RepoDir 'packages\pi-agent-npm-shrinkwrap.json') (Join-Path $dir 'npm-shrinkwrap.json')
    "{`"version`":`"$version`",`"dependencies`":{`"example-package`":`"1.0.0`"}}" | Set-Content (Join-Path $dir 'package.json')
    'entry' | Set-Content (Join-Path $dir 'dist\bundle\cli.js')
    Write-TestPatchedPiSession (Join-Path $dir 'dist\core\agent-session.js')
    (Get-PiReleaseDigest $dir) | Set-Content (Join-Path $dir '.release.sha256') -NoNewline
    Assert-False (Test-PiRelease $dir $version $lock) 'release missing dependency closure must fail'
    New-Item -ItemType Directory -Force -Path (Join-Path $dir 'node_modules\example-package') | Out-Null
    '{}' | Set-Content (Join-Path $dir 'node_modules\example-package\package.json')
    (Get-PiReleaseDigest $dir) | Set-Content (Join-Path $dir '.release.sha256') -NoNewline
    Assert-True (Test-PiRelease $dir $version $lock)
}

function test_sync_ai_instructions_handles_optional_sources_and_preserves_previous_content {
    $script:DotfilesDir = Join-Path $env:USERPROFILE 'dotfiles'
    $source = Join-Path $script:DotfilesDir 'config\shared\ai'
    $pi = Join-Path $env:USERPROFILE '.pi\agent\AGENTS.md'
    $hermes = Join-Path $env:USERPROFILE '.hermes\SOUL.md'
    New-Item -ItemType Directory -Force -Path $source, (Split-Path $pi -Parent) | Out-Null
    Copy-Item -LiteralPath (Join-Path $script:RepoDir 'config\shared\ai\install-manifest.json') -Destination $source
    Set-Content -LiteralPath $pi -Value 'previous Pi instructions'
    Set-Content -LiteralPath (Join-Path $source 'SOUL.md') -Value 'new Hermes instructions'

    SyncAiInstructions
    Assert-Equals 'previous Pi instructions' (Get-Content -LiteralPath $pi)
    Assert-Equals 'new Hermes instructions' (Get-Content -LiteralPath $hermes)

    Set-Content -LiteralPath (Join-Path $source 'AGENTS.md') -Value 'new Pi instructions'
    $script:Dry = $true
    try {
        SyncAiInstructions
        Assert-Equals 'previous Pi instructions' (Get-Content -LiteralPath $pi)
    } finally { $script:Dry = $false }

    SyncAiInstructions
    SyncAiInstructions
    Assert-Equals 'new Pi instructions' (Get-Content -LiteralPath $pi)
    $backups = @(Get-ChildItem -LiteralPath (Split-Path $pi -Parent) -Filter 'AGENTS.md.backup.*')
    Assert-Equals 1 $backups.Count
    Assert-Equals 'previous Pi instructions' (Get-Content -LiteralPath $backups[0].FullName)
}

function test_sync_ai_instructions_reads_manifest_and_rejects_parent_traversal {
    $script:DotfilesDir = Join-Path $env:USERPROFILE 'dotfiles'
    $source = Join-Path $script:DotfilesDir 'config\shared\ai'
    New-Item -ItemType Directory -Force -Path $source | Out-Null
    Set-Content -LiteralPath (Join-Path $source 'rules.md') -Value 'shared rules'
    $manifest = Join-Path $source 'install-manifest.json'
    '{"instructions":[{"source":"rules.md","target":"custom/rules.md"}]}' |
        Set-Content -LiteralPath $manifest
    SyncAiInstructions
    Assert-Equals 'shared rules' (Get-Content -LiteralPath (Join-Path $env:USERPROFILE 'custom\rules.md'))

    '{"instructions":[{"source":"rules.md","target":"../escaped.md"}]}' |
        Set-Content -LiteralPath $manifest
    Assert-Throws { SyncAiInstructions } 'parent traversal must fail closed'
    Assert-False (Test-Path -LiteralPath (Join-Path $script:_TestTmp.FullName 'escaped.md'))
}

function test_sync_ai_skills_copies_only_declared_skill_directories {
    $script:DotfilesDir = Join-Path $env:USERPROFILE 'dotfiles'
    $source = Join-Path $script:DotfilesDir 'config\shared\ai'
    $shared = Join-Path $source 'skills\example'
    $native = Join-Path $source 'hermes\skills\native'
    $incomplete = Join-Path $source 'skills\incomplete'
    $sharedTarget = Join-Path $env:USERPROFILE '.agents\skills\example'
    $nativeTarget = Join-Path $env:USERPROFILE '.hermes\skills\native'
    $rex = Join-Path $env:USERPROFILE '.agents\skills\rex'
    $reference = Join-Path $shared 'references'
    New-Item -ItemType Directory -Force -Path $reference, $native, $incomplete, $rex, $sharedTarget | Out-Null
    Copy-Item -LiteralPath (Join-Path $script:RepoDir 'config\shared\ai\install-manifest.json') -Destination $source
    Set-Content -LiteralPath (Join-Path $shared 'SKILL.md') -Value 'shared skill'
    Set-Content -LiteralPath (Join-Path $reference 'guide.md') -Value 'reference'
    Set-Content -LiteralPath (Join-Path $native 'SKILL.md') -Value 'Hermes skill'
    Set-Content -LiteralPath (Join-Path $rex 'SKILL.md') -Value 'local Rex skill'
    Set-Content -LiteralPath (Join-Path $sharedTarget 'SKILL.md') -Value 'old shared skill'

    SyncAiSkills
    SyncAiSkills

    Assert-Equals 'shared skill' (Get-Content -LiteralPath (Join-Path $sharedTarget 'SKILL.md'))
    Assert-Equals 'reference' (Get-Content -LiteralPath (Join-Path $sharedTarget 'references\guide.md'))
    Assert-Equals 'Hermes skill' (Get-Content -LiteralPath (Join-Path $nativeTarget 'SKILL.md'))
    Assert-Equals 'local Rex skill' (Get-Content -LiteralPath (Join-Path $rex 'SKILL.md'))
    Assert-False (Test-Path -LiteralPath (Join-Path $env:USERPROFILE '.agents\skills\incomplete'))
    $backupRoot = Join-Path $env:LOCALAPPDATA 'dotfiles\skill-backups\shared'
    $backups = @(Get-ChildItem -LiteralPath $backupRoot -Directory)
    Assert-Equals 1 $backups.Count
    Assert-Equals 'old shared skill' (Get-Content -LiteralPath (Join-Path $backups[0].FullName 'SKILL.md'))

    Remove-Item -LiteralPath $shared, $native -Recurse
    SyncAiSkills
    Assert-True (Test-Path -LiteralPath $sharedTarget)
    Assert-True (Test-Path -LiteralPath $nativeTarget)
}

function Initialize-TestPiConfigSeeds {
    $script:DotfilesDir = Join-Path $env:USERPROFILE 'dotfiles'
    $seedDir = Join-Path $script:DotfilesDir 'config\shared\ai\pi'
    $mergeDir = Join-Path $script:DotfilesDir 'scripts\seed_merge'
    $packages = Join-Path $script:DotfilesDir 'packages'
    New-Item -ItemType Directory -Force -Path $seedDir, $mergeDir, $packages | Out-Null
    Copy-Item (Join-Path $script:RepoDir 'scripts\seed_merge\*') $mergeDir
    Copy-Item (Join-Path $script:RepoDir 'packages\pi-extensions-release.json') $packages
    Copy-Item (Join-Path $script:RepoDir 'config\shared\ai\pi\settings.json') $seedDir
    '{}' | Set-Content -LiteralPath (Join-Path $seedDir 'mcp.json')
    foreach ($name in 'keybindings.json', 'web-search.json') {
        '{}' | Set-Content -LiteralPath (Join-Path $seedDir $name)
    }
    'extension' | Set-Content -LiteralPath (Join-Path $seedDir 'codex-status.js')

    return [pscustomobject]@{
        Source = Join-Path $seedDir 'codex-status.js'
        Target = Join-Path $env:USERPROFILE '.pi\agent\extensions\codex-status.js'
    }
}

function test_syncpiconfigs_restores_direct_copy_when_staged_replacement_fails {
    Initialize-TestPiConfigSeeds | Out-Null
    $destination = Join-Path $env:USERPROFILE '.pi\agent\extensions\codex-status.js'
    New-Item -ItemType Directory -Force -Path (Split-Path $destination -Parent) | Out-Null
    'old extension' | Set-Content -LiteralPath $destination
    $script:DirectCopyDestination = $destination
    Set-CommandMock 'Move-Item' {
        param($LiteralPath, $Destination, [switch]$Force, $ErrorAction)
        if ($LiteralPath -like "$($script:DirectCopyDestination).tmp.*" -and $Destination -eq $script:DirectCopyDestination) {
            throw 'simulated direct replacement failure'
        }
        Microsoft.PowerShell.Management\Move-Item -LiteralPath $LiteralPath -Destination $Destination -Force:$Force -ErrorAction $ErrorAction
    }

    $failure = $null
    try {
        SyncPiConfigs
    } catch {
        $failure = $_.Exception.Message
    }

    Assert-Contains $failure 'simulated direct replacement failure'
    Assert-Equals 'old extension' ((Get-Content -Raw -LiteralPath $destination).Trim())
    Assert-Equals 0 @(Get-ChildItem -LiteralPath (Split-Path $destination -Parent) -Filter 'codex-status.js.tmp.*' -Force).Count
    Assert-Equals 0 @(Get-ChildItem -LiteralPath (Split-Path $destination -Parent) -Filter 'codex-status.js.backup.*' -Force).Count
}

function test_syncpiconfigs_rejects_directory_direct_copy_destination {
    Initialize-TestPiConfigSeeds | Out-Null
    $destination = Join-Path $env:USERPROFILE '.pi\agent\extensions\codex-status.js'
    New-Item -ItemType Directory -Force -Path $destination | Out-Null

    $failure = $null
    try {
        SyncPiConfigs
    } catch {
        $failure = $_.Exception.Message
    }

    Assert-Contains $failure 'Pi config destination is a directory'
    Assert-Contains $failure $destination
    Assert-True (Test-Path -LiteralPath $destination -PathType Container) 'directory collision should remain'
    Assert-False (Test-Path -LiteralPath (Join-Path $destination 'codex-status.js')) 'source should not be copied inside destination directory'
}

function test_syncpiconfigs_creates_writable_seed_files {
    Initialize-TestPiConfigSeeds | Out-Null
    $seedDir = Join-Path $script:DotfilesDir 'config\shared\ai\pi'
    '{"app.model.cycleForward":[],"app.model.cycleBackward":[]}' | Set-Content (Join-Path $seedDir 'keybindings.json')
    '{"workflow":"none"}' | Set-Content (Join-Path $seedDir 'web-search.json')
    '{"mcpServers":{"unixOnly":{"command":"unix"}}}' | Set-Content (Join-Path $seedDir 'mcp.json')
    'extension' | Set-Content (Join-Path $seedDir 'codex-status.js')
    $extensionDir = Join-Path $env:USERPROFILE '.pi\agent\extensions'
    $staleFastMode = Join-Path $extensionDir 'fast-mode'
    $baseDir = Join-Path $env:LOCALAPPDATA 'dotfiles\pi'
    New-Item -ItemType Directory -Force -Path $staleFastMode, $baseDir | Out-Null
    'old Pi extension' | Set-Content (Join-Path $staleFastMode 'index.ts')
    $staleReview = Join-Path $extensionDir 'review'
    New-Item -ItemType Directory -Force -Path $staleReview | Out-Null
    'obsolete' | Set-Content (Join-Path $staleReview 'obsolete.ts')

    SyncPiConfigs

    $settings = Join-Path $env:USERPROFILE '.pi\agent\settings.json'
    $keybindings = Join-Path $env:USERPROFILE '.pi\agent\keybindings.json'
    $webSearch = Join-Path $env:USERPROFILE '.pi\web-search.json'
    $mcp = Join-Path $env:USERPROFILE '.pi\agent\mcp.json'
    $extensionDir = Join-Path $env:USERPROFILE '.pi\agent\extensions'
    Assert-FileExists $settings
    $pin = Get-Content -Raw (Join-Path $script:DotfilesDir 'packages\pi-extensions-release.json') | ConvertFrom-Json
    $applied = Get-Content -Raw $settings | ConvertFrom-Json
    Assert-Equals "./locked-extensions/releases/$($pin.releaseId)/node_modules/pi-web-access" $applied.packages[0]
    Assert-Contains (Get-Content -Raw (Join-Path $baseDir 'settings.json')) '@PI_EXTENSIONS_RELEASE@'
    Assert-FileExists $keybindings
    Assert-FileExists $webSearch
    Assert-FileExists $mcp
    Assert-FileExists (Join-Path $baseDir 'settings.json')
    Assert-FileExists (Join-Path $baseDir 'keybindings.json')
    Assert-FileExists (Join-Path $baseDir 'web-search.json')
    Assert-FileExists (Join-Path $baseDir 'mcp.json')
    $keys = Get-Content -Raw $keybindings | ConvertFrom-Json
    Assert-Equals 0 @($keys.'app.model.cycleForward').Count
    Assert-Equals 0 @($keys.'app.model.cycleBackward').Count
    Assert-Equals 'none' (Get-Content -Raw $webSearch | ConvertFrom-Json).workflow
    Assert-Contains (Get-Content -Raw $mcp) '"unixOnly"'
    Assert-False ((Get-Content -Raw $mcp) -like '*windowsOnly*') 'Windows should deploy the shared MCP seed'
    Assert-FileExists (Join-Path $extensionDir 'codex-status.js')
    Assert-False (Test-Path -LiteralPath (Join-Path $extensionDir 'autoresearch')) 'Pi config sync must not install autoresearch'
    Assert-False (Test-Path -LiteralPath $staleFastMode) 'Pi fast mode should not remain installed'
    $backups = @(Get-ChildItem -LiteralPath (Split-Path $extensionDir -Parent) -Directory -Filter 'fast-mode.backup.*')
    Assert-Equals 1 $backups.Count
    Assert-Equals 'old Pi extension' (Get-Content -LiteralPath (Join-Path $backups[0].FullName 'index.ts'))
    Assert-FileExists (Join-Path $staleReview 'obsolete.ts')
    Assert-False ([bool](Get-Item $settings).LinkType) 'Pi settings should stay writable'
}

function test_syncpiconfigs_rejects_overlapping_sync {
    $paths = Initialize-TestPiConfigSeeds
    New-Item -ItemType Directory -Force -Path (Split-Path $paths.Target -Parent) | Out-Null
    '{"globalConcurrencyLimit":99}' | Set-Content -LiteralPath $paths.Target
    $script:NestedPiConfigSyncAttempted = $false
    $script:NestedPiConfigSyncFailure = $null
    Set-CommandMock 'Copy-Item' {
        param($LiteralPath, $Destination, [switch]$Force, [switch]$Recurse, $ErrorAction)
        if (-not $script:NestedPiConfigSyncAttempted -and $LiteralPath -eq $paths.Source -and $Destination -like '*.tmp.*') {
            $script:NestedPiConfigSyncAttempted = $true
            try {
                SyncPiConfigs
            } catch {
                $script:NestedPiConfigSyncFailure = $_.Exception.Message
            }
        }
        if ($null -eq $ErrorAction) {
            Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force:$Force -Recurse:$Recurse
        } else {
            Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force:$Force -Recurse:$Recurse -ErrorAction $ErrorAction
        }
    }

    SyncPiConfigs

    $lockPath = Join-Path $env:LOCALAPPDATA 'dotfiles\pi\sync.lock'
    Assert-True $script:NestedPiConfigSyncAttempted 'nested sync should be attempted'
    Assert-Contains $script:NestedPiConfigSyncFailure 'Pi config sync lock unavailable'
    Assert-Contains $script:NestedPiConfigSyncFailure $lockPath
}

function test_syncpiconfigs_skips_only_unchanged_regular_direct_copies {
    if (Try-Skip-If-No-Symlink-Privilege) { return }
    Initialize-TestPiConfigSeeds | Out-Null
    $seedDir = Join-Path $script:DotfilesDir 'config\shared\ai\pi'
    $extensionDir = Join-Path $env:USERPROFILE '.pi\agent\extensions'
    New-Item -ItemType Directory -Force -Path $extensionDir | Out-Null
    'linked replacement' | Set-Content -LiteralPath (Join-Path $seedDir 'codex-status.js')
    $external = Join-Path $script:_TestTmp.FullName 'external-codex-status.js'
    'external' | Set-Content -LiteralPath $external
    New-Item -ItemType SymbolicLink -Path (Join-Path $extensionDir 'codex-status.js') -Target $external | Out-Null

    $script:PiConfigCopies = @()
    Set-CommandMock 'Copy-Item' {
        param($LiteralPath, $Destination, [switch]$Force, [switch]$Recurse)
        $script:PiConfigCopies += $Destination
        Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force:$Force -Recurse:$Recurse
    }

    SyncPiConfigs

    $linkedExtension = Join-Path $extensionDir 'codex-status.js'
    Assert-Equals 1 @($script:PiConfigCopies | Where-Object { $_ -like "$linkedExtension.tmp.*" }).Count
    Assert-False ([bool](Get-Item -LiteralPath $linkedExtension -Force).LinkType) 'linked extension should become a regular file'
    Assert-Equals 'linked replacement' ((Get-Content -Raw -LiteralPath $linkedExtension).Trim())
    Assert-Equals 'external' ((Get-Content -Raw -LiteralPath $external).Trim())
}
