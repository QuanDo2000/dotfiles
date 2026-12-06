$ErrorActionPreference = 'Stop'

$dotfile = Join-Path $PSScriptRoot '..\..\dotfile.ps1'
. $dotfile -NoMain
Refresh-ProcessPath
$nvim = Get-NeovimCommand
if (-not $nvim) { throw 'nvim executable not found' }

$root = Join-Path $env:RUNNER_TEMP 'neovim-integration'
if (Test-Path -LiteralPath $root) { Remove-Item -Recurse -Force $root }
$env:XDG_CONFIG_HOME = Join-Path $root 'config'
$env:XDG_DATA_HOME = Join-Path $root 'data'
$env:XDG_CACHE_HOME = Join-Path $root 'cache'
New-Item -ItemType Directory -Force -Path $env:XDG_CONFIG_HOME, $env:XDG_DATA_HOME, $env:XDG_CACHE_HOME | Out-Null

$config = Join-Path $env:XDG_CONFIG_HOME 'nvim'
Copy-Item -Recurse (Join-Path $PSScriptRoot '..\..\config\shared\config\nvim') $config

# Exercise bootstrap and restore with an empty data directory and no CC override.
Remove-Item Env:CC -ErrorAction SilentlyContinue
Sync-NeovimPlugins
if (Test-Path Env:CC) { throw 'Neovim sync leaked its compiler override' }
$output = (& $nvim --headless "+lua require('config.sync').report_current()" '+qa' 2>&1) -join "`n"
if ($LASTEXITCODE -ne 0 -or -not $output.Contains('RAW_NEOVIM_SYNC_CURRENT')) {
    throw "Fresh Neovim runtime is not current: $output"
}

$env:DOTFILE_NVIM_SYNC = '1'
$env:RAW_CONFIG_PARSE_ONLY = '1'
$env:RAW_CONFIG_TEST = (Join-Path $PSScriptRoot '..\nvim\raw_config.lua').Replace('\', '/')
try {
    $rawOutput = (& $nvim --headless -c 'lua dofile(vim.env.RAW_CONFIG_TEST)' '+qa' 2>&1) -join "`n"
    $rawExitCode = $LASTEXITCODE
} finally {
    Remove-Item Env:DOTFILE_NVIM_SYNC, Env:RAW_CONFIG_PARSE_ONLY, Env:RAW_CONFIG_TEST -ErrorAction SilentlyContinue
}
if ($rawExitCode -ne 0 -or -not $rawOutput.Contains('RAW_CONFIG_OK')) {
    throw "Raw Neovim config check failed: $rawOutput"
}
