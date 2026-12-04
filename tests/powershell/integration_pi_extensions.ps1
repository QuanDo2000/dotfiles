$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $repo 'dotfile.ps1') -NoMain
$script:DotfilesDir = $repo
$script:Dry = $false

InstallPiExtensions
$pins = Get-PiExtensionsPins
$release = Join-Path $env:USERPROFILE ".pi\agent\locked-extensions\releases\$($pins.releaseId)"
if (-not (Test-PiExtensionsRelease $release $pins)) { throw 'Pi extension release validation failed' }

if (Test-Path -LiteralPath (Join-Path $release 'node_modules\pi-memory')) { throw 'Unexpected pi-memory package' }
