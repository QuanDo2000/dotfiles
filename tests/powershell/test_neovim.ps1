# Windows Neovim synchronization tests.

function TestSetup {
    Initialize-TestEnv | Out-Null
}

function TestTeardown {
    Clear-TestEnv
}

function test_neovim_plugin_sync_verifies_installed_directories {
    $script:Dry = $false
    $env:LOCALAPPDATA = Join-Path $env:USERPROFILE 'AppData\Local'
    $lazyRoot = Join-Path $env:LOCALAPPDATA 'nvim-data\lazy'
    $originalGetNeovim = (Get-Command Get-NeovimCommand).ScriptBlock
    $env:DOTFILE_NVIM_SYNC = 'previous'
    $previousCompiler = $env:CC
    Remove-Item Env:CC -ErrorAction SilentlyContinue
    $script:SeenNvimSync = $null
    $script:NvimCalls = @()
    $toolDir = Join-Path $env:USERPROFILE 'new-winget-tools'
    Set-UserPath $toolDir
    # Simulate Windows application discovery: a fake .exe on a semicolon-
    # separated PATH is not discoverable by native Get-Command on Unix.
    Set-CommandMock 'Get-Command' {
        Assert-Equals 'gcc.exe' $args[0]
        if (($env:Path -split ';') -contains $toolDir) {
            [pscustomobject]@{ Source = Join-Path $toolDir 'gcc.exe' }
        }
    }
    Set-FunctionMock 'Get-NeovimCommand' {
        Assert-True (($env:Path -split ';') -contains $toolDir) 'refresh PATH before discovering nvim'
        'nvim'
    }
    Set-CommandMock 'nvim' {
        $script:NvimCalls += ,($args -join ' ')
        $global:LASTEXITCODE = 0
        if (($args -join ' ') -like '*stdpath*') {
            Join-Path $env:LOCALAPPDATA 'nvim-data'
        } else {
            $script:SeenNvimSync = $env:DOTFILE_NVIM_SYNC
            if (($args -join ' ') -like '*restore_runtime*') {
                Assert-Equals 'gcc' $env:CC
                'RAW_NEOVIM_SYNC_OK'
            }
        }
    }

    try {
        Assert-Throws { Sync-NeovimPlugins } 'missing core plugin directories must fail setup'
        New-Item -ItemType Directory -Force -Path (Join-Path $lazyRoot 'lazy.nvim'), (Join-Path $lazyRoot 'snacks.nvim') | Out-Null
        $installedOutput = Sync-NeovimPlugins 3>&1 | Out-String
        Assert-False (Test-Path Env:CC) 'sync must not leak CC into the caller'
    } finally {
        $env:CC = $previousCompiler
        Clear-CommandMock 'nvim'
        Clear-CommandMock 'Get-Command'
        Set-FunctionMock 'Get-NeovimCommand' $originalGetNeovim
    }

    Assert-Equals '1' $script:SeenNvimSync
    Assert-Equals 'previous' $env:DOTFILE_NVIM_SYNC
    Assert-Contains $script:NvimCalls[1] 'report_current()'
    Assert-Contains $script:NvimCalls[2] 'restore_runtime(false)'
    Assert-False ($installedOutput -like '*Neovim plugin sync did not install*') 'installed directories should satisfy plugin sync verification'
    Remove-Item Env:DOTFILE_NVIM_SYNC
}

function test_neovim_plugin_sync_skips_full_restore_when_runtime_is_current {
    $script:Dry = $false
    $env:LOCALAPPDATA = Join-Path $env:USERPROFILE 'AppData\Local'
    $dataPath = Join-Path $env:LOCALAPPDATA 'nvim-data'
    $originalGetNeovim = (Get-Command Get-NeovimCommand).ScriptBlock
    $script:NvimCalls = @()
    $script:ProbeSync = $null
    $env:DOTFILE_NVIM_SYNC = '1'
    Set-FunctionMock 'Get-NeovimCommand' { 'nvim' }
    Set-CommandMock 'nvim' {
        $script:NvimCalls += ,($args -join ' ')
        $global:LASTEXITCODE = 0
        if (($args -join ' ') -like '*stdpath*') { return $dataPath }
        $script:ProbeSync = $env:DOTFILE_NVIM_SYNC
        'RAW_NEOVIM_SYNC_CURRENT'
    }

    try {
        Sync-NeovimPlugins
    } finally {
        Clear-CommandMock 'nvim'
        Set-FunctionMock 'Get-NeovimCommand' $originalGetNeovim
    }

    Assert-Equals 2 $script:NvimCalls.Count
    Assert-Contains $script:NvimCalls[0] 'stdpath'
    Assert-Equals '0' $script:ProbeSync
    Assert-Equals '1' $env:DOTFILE_NVIM_SYNC
    Assert-Contains $script:NvimCalls[1] 'report_current()'
    Assert-False ($script:NvimCalls[1].Contains("restore_runtime(")) 'current runtime must skip full plugin restore'
    Remove-Item Env:DOTFILE_NVIM_SYNC
}

function test_windows_lazy_sync_prepares_parent_and_fetches_locked_commit {
    $config = Get-Content -Raw (Join-Path $script:RepoDir 'config\shared\config\nvim\init.lua')
    Assert-Contains $config 'vim.fn.mkdir(vim.fs.dirname(lazypath), "p")'
    Assert-Contains $config '{ "git", "-C", lazypath, "fetch", "--filter=blob:none", "origin" }'
}

function test_neovim_plugin_sync_fails_without_success_marker {
    $script:Dry = $false
    $originalGetNeovim = (Get-Command Get-NeovimCommand).ScriptBlock
    $previousCompiler = $env:CC
    $env:CC = 'custom-compiler'
    $script:RanRestore = $false
    Set-FunctionMock 'Get-NeovimCommand' { 'nvim' }
    Set-CommandMock 'nvim' {
        $global:LASTEXITCODE = 0
        if (($args -join ' ') -like '*stdpath*') { return (Join-Path $env:LOCALAPPDATA 'nvim-data') }
        if (($args -join ' ') -like '*restore_runtime*') {
            $script:RanRestore = $true
            Assert-Equals 'custom-compiler' $env:CC
            'Lazy build failed'
        }
    }

    try {
        Assert-Throws { Sync-NeovimPlugins } 'missing sync marker must fail setup'
        Assert-True $script:RanRestore 'the restore must run before failing'
        Assert-Equals 'custom-compiler' $env:CC
    } finally {
        $env:CC = $previousCompiler
        Clear-CommandMock 'nvim'
        Set-FunctionMock 'Get-NeovimCommand' $originalGetNeovim
    }
}

function test_getneovimcommand_selects_first_application_when_multiple_are_on_path {
    Set-CommandMock 'Get-Command' {
        [pscustomobject]@{ Source = 'C:\first\nvim.exe' }
        [pscustomobject]@{ Source = 'C:\second\nvim.exe' }
    }
    try {
        $resolved = @(Get-NeovimCommand)
        Assert-Equals 1 $resolved.Count
        Assert-Equals 'C:\first\nvim.exe' $resolved[0]
    } finally {
        Clear-CommandMock 'Get-Command'
    }
}

function test_getneovimcommand_uses_winget_fallback {
    $env:LOCALAPPDATA = Join-Path $env:USERPROFILE 'AppData\Local'
    $nvim = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\nvim.exe'
    New-Item -ItemType Directory -Force -Path (Split-Path $nvim -Parent) | Out-Null
    New-Item -ItemType File -Path $nvim | Out-Null
    Set-CommandMock 'Get-Command' { return $null }

    $previousProgramFiles = $env:ProgramFiles
    try {
        $env:ProgramFiles = Join-Path $env:USERPROFILE 'Program Files'
        $result = Get-NeovimCommand
    } finally {
        $env:ProgramFiles = $previousProgramFiles
        Clear-CommandMock 'Get-Command'
    }

    Assert-Equals $nvim $result
}
