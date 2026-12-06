function TestSetup {
    $null = Initialize-TestEnv
    $env:DOTFILES_DIR = Join-Path (Join-Path $env:USERPROFILE 'parent with spaces') 'dotfiles'
    $script:BootstrapMock = @{
        Calls = [System.Collections.Generic.List[string]]::new()
        GitAvailable = $false
        WingetExit = 0
    }
}

function TestTeardown { Clear-TestEnv }

function Invoke-TestBootstrap {
    $bootstrapMock = $script:BootstrapMock
    function Get-Command {
        [CmdletBinding()]
        param($Name, $CommandType)
        if ($CommandType -ne 'Application') { throw "Expected native application lookup for $Name" }
        if ($Name -eq 'winget.exe') { [pscustomobject]@{ Source = 'Invoke-MockBootstrapWinget' } }
        if ($Name -eq 'git.exe' -and $bootstrapMock.GitAvailable) {
            [pscustomobject]@{ Source = 'Invoke-MockBootstrapGit' }
        }
    }
    function Invoke-MockBootstrapWinget {
        $bootstrapMock.Calls.Add("winget $($args -join ' ')")
        $global:LASTEXITCODE = $bootstrapMock.WingetExit
        $bootstrapMock.GitAvailable = $global:LASTEXITCODE -eq 0
    }
    function Invoke-MockBootstrapGit {
        $bootstrapMock.Calls.Add("git $($args -join ' ')")
        $checkout = $args[-1]
        [IO.Directory]::CreateDirectory($checkout) | Out-Null
        'Set-Content -LiteralPath (Join-Path $PSScriptRoot configured) -Value ok' |
            Set-Content -LiteralPath (Join-Path $checkout 'dotfile.ps1')
        $global:LASTEXITCODE = 0
    }
    & (Join-Path $script:RepoDir 'scripts/bootstrap.ps1')
}

function test_bootstrap_windows_installs_git_and_runs_setup {
    Invoke-TestBootstrap
    Assert-Equals 0 $LASTEXITCODE
    Assert-Equals 2 $script:BootstrapMock.Calls.Count
    Assert-Equals 'winget install --id Git.Git --exact --source winget --accept-package-agreements --accept-source-agreements' $script:BootstrapMock.Calls[0]
    Assert-Equals "git clone https://github.com/QuanDo2000/dotfiles.git $env:DOTFILES_DIR" $script:BootstrapMock.Calls[1]
    Assert-FileExists (Join-Path $env:DOTFILES_DIR 'configured')
}

function test_bootstrap_windows_skips_installed_git {
    $script:BootstrapMock.GitAvailable = $true
    Invoke-TestBootstrap
    Assert-Equals 1 $script:BootstrapMock.Calls.Count
    Assert-FileExists (Join-Path $env:DOTFILES_DIR 'configured')
}

function test_bootstrap_windows_stops_on_install_failure {
    $script:BootstrapMock.WingetExit = 5
    Assert-Throws { Invoke-TestBootstrap }
    Assert-Equals 1 $script:BootstrapMock.Calls.Count
    Assert-False (Test-Path -LiteralPath $env:DOTFILES_DIR)
}

function test_bootstrap_windows_rejects_existing_checkout {
    [IO.Directory]::CreateDirectory($env:DOTFILES_DIR) | Out-Null
    Assert-Throws { Invoke-TestBootstrap }
    Assert-Equals 0 $script:BootstrapMock.Calls.Count
}
