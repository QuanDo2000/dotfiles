# Shared helpers for the PowerShell test suite. Dot-sourced by runner.ps1
# before each test file. Mirrors the responsibilities of tests/bash/helpers.sh.

$script:RepoDir = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$script:DotfileScript = Join-Path $script:RepoDir 'dotfile.ps1'

# Load dotfile.ps1 functions without running elevation or main dispatch.
# Dot-sourced so $script:* variables and functions land in the caller's scope.
. $script:DotfileScript -NoMain

# --- Assertions ---------------------------------------------------------------
# Append failure messages to $script:Errors; runner inspects it to decide PASS/FAIL.

function Assert-Equals($Expected, $Actual) {
    if ($Expected -ne $Actual) {
        $script:Errors.Add("  Assert-Equals FAILED: expected '$Expected', got '$Actual'")
    }
}

function Assert-Contains($Haystack, $Needle) {
    if (-not ([string]$Haystack).Contains([string]$Needle)) {
        $script:Errors.Add("  Assert-Contains FAILED: '$Haystack' does not contain '$Needle'")
    }
}

function Assert-True($Condition, $Message = 'condition was false') {
    if (-not $Condition) { $script:Errors.Add("  Assert-True FAILED: $Message") }
}

function Assert-False($Condition, $Message = 'condition was true') {
    if ($Condition) { $script:Errors.Add("  Assert-False FAILED: $Message") }
}

function Assert-Throws([scriptblock]$Action, $Message = 'action did not throw') {
    try {
        & $Action
        $script:Errors.Add("  Assert-Throws FAILED: $Message")
    } catch { }
}

function Assert-FileExists($Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        $script:Errors.Add("  Assert-FileExists FAILED: '$Path' does not exist")
    }
}

function Assert-DirectoryExists($Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        $script:Errors.Add("  Assert-DirectoryExists FAILED: '$Path' does not exist")
    }
}

function Skip-Test([string]$Reason) {
    $script:CurrentTestSkipped = $Reason
}

function Try-Skip-If-No-Symlink-Privilege {
    $probeSource = Join-Path $env:USERPROFILE "symlink-probe-source-$([Guid]::NewGuid().ToString('N'))"
    $probeTarget = "$probeSource.link"
    'probe' | Set-Content -LiteralPath $probeSource
    try {
        New-Item -ItemType SymbolicLink -Path $probeTarget -Target $probeSource -ErrorAction Stop | Out-Null
        return $false
    } catch {
        if (Test-SymlinkPrivilegeError $_.Exception) {
            Skip-Test 'symlink privilege unavailable'
            return $true
        }
        throw
    } finally {
        Remove-Item -LiteralPath $probeTarget, $probeSource -Force -ErrorAction SilentlyContinue
    }
}

# --- Fixtures -----------------------------------------------------------------

# Reset all $script:* state owned by dotfile.ps1 to defaults.
function Reset-DotfileState {
    # Fixtures may point the launcher at a temporary checkout that is deleted on teardown.
    $script:DotfilesDir = $script:RepoDir
    $script:Dry = $false
    $script:Quiet = $false
    $script:Force = $false
    $script:VerifyFailed = $false
    $script:OverwriteAll = $false
    $script:BackupAll = $false
    $script:SkipAll = $false
    $script:SymlinkPrivilegeChecked = $false
    $script:TestUserPath = ''
}

# Create an isolated temp dir + fake HOME. Returns the temp dir path.
# Stashes originals in $script:_OrigHome / $script:_TestTmp for cleanup.
function Initialize-TestEnv {
    $script:_TestTmp = New-Item -ItemType Directory -Force -Path (Join-Path ([IO.Path]::GetTempPath()) ("dot_" + [Guid]::NewGuid().ToString('N')))
    $script:_OrigHome = $env:USERPROFILE
    $script:_OrigHomeEnv = $env:HOME
    $script:_OrigDotfiles = $env:DOTFILES_DIR
    $script:_OrigAppData = $env:APPDATA
    $script:_OrigLocalAppData = $env:LOCALAPPDATA
    $script:_OrigProcessPath = $env:Path
    $env:USERPROFILE = Join-Path $script:_TestTmp.FullName 'home'
    $env:HOME = $env:USERPROFILE
    $env:APPDATA = Join-Path $env:USERPROFILE 'AppData\Roaming'
    $env:LOCALAPPDATA = Join-Path $env:USERPROFILE 'AppData\Local'
    $env:DOTFILES_DIR = Join-Path $env:USERPROFILE 'dotfiles'
    New-Item -ItemType Directory -Force -Path $env:USERPROFILE | Out-Null
    return $script:_TestTmp.FullName
}

# Shadow a native command with a PowerShell function. $ScriptBlock receives
# the mock's args; set $global:LASTEXITCODE inside it to simulate exit codes.
# Remove the shadow with `Remove-Item function:\<name>`.
function Set-CommandMock {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$ScriptBlock
    )
    Set-Item -Path "function:global:$Name" -Value $ScriptBlock
}

function Set-FunctionMock {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$ScriptBlock
    )
    Set-Item -Path "function:$Name" -Value $ScriptBlock
}

function Clear-CommandMock {
    param([Parameter(Mandatory)][string]$Name)
    Remove-Item "function:$Name" -ErrorAction SilentlyContinue
    Remove-Item "function:global:$Name" -ErrorAction SilentlyContinue
}

# Install these once when loading the suite, not only in Initialize-TestEnv:
# tests without a HOME fixture must be isolated too. Never restore native User
# persistence in teardown; interruption must be harmless to the real account.
Set-FunctionMock 'Get-UserPath' { $script:TestUserPath }
Set-FunctionMock 'Set-UserPath' { param($Value) $script:TestUserPath = $Value }

function Clear-TestEnv {
    $env:Path = $script:_OrigProcessPath
    if ($null -eq $script:_OrigHome) { Remove-Item Env:USERPROFILE -ErrorAction SilentlyContinue } else { $env:USERPROFILE = $script:_OrigHome }
    if ($null -eq $script:_OrigHomeEnv) { Remove-Item Env:HOME -ErrorAction SilentlyContinue } else { $env:HOME = $script:_OrigHomeEnv }
    $env:DOTFILES_DIR = $script:_OrigDotfiles
    if ($null -eq $script:_OrigAppData) {
        Remove-Item Env:APPDATA -ErrorAction SilentlyContinue
    } else {
        $env:APPDATA = $script:_OrigAppData
    }
    if ($null -eq $script:_OrigLocalAppData) {
        Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue
    } else {
        $env:LOCALAPPDATA = $script:_OrigLocalAppData
    }
    if ($script:_TestTmp -and (Test-Path $script:_TestTmp.FullName)) {
        Remove-Item -Recurse -Force $script:_TestTmp.FullName -ErrorAction SilentlyContinue
    }
}
