# Windows-only smoke test: run the exact quick start with a local download stub.
$ErrorActionPreference = 'Stop'
$readme = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '../../README.md')
$match = [regex]::Match($readme, '(?m)^### Windows\r?\n(?:(?!^### )[\s\S])*?^```powershell\r?\n([^\r\n]+)\r?\n^```\r?$')
if (-not $match.Success) { throw 'Expected a one-line PowerShell quick start in README.md.' }
$quickStart = [scriptblock]::Create($match.Groups[1].Value)

function Invoke-WebRequest {
    [CmdletBinding()]
    param([switch]$UseBasicParsing, [int]$MaximumRedirection, [string]$Uri, [string]$OutFile)

    if (-not $UseBasicParsing -or -not $PSBoundParameters.ContainsKey('MaximumRedirection') -or
        $MaximumRedirection -ne 0 -or $Uri -cne 'https://raw.githubusercontent.com/QuanDo2000/dotfiles/main/scripts/bootstrap.ps1') {
        throw 'Quick start passed unexpected download options.'
    }
    if ((Get-ExecutionPolicy) -ne 'RemoteSigned') { throw 'Expected RemoteSigned before downloading.' }
    $fixture.DownloadDir = Split-Path -Parent $OutFile
    Set-Content -LiteralPath $OutFile -Value '$fixture.Ran = $true; exit 0'
    if ($fixture.FailDownload) { throw 'Mock download failed.' }
}

$previousPolicy = Get-ExecutionPolicy -Scope Process
try {
    foreach ($failDownload in @($false, $true)) {
        Set-ExecutionPolicy -Scope Process -ExecutionPolicy Restricted -Force
        if ((Get-ExecutionPolicy) -ne 'Restricted') { throw 'Could not start the test under Restricted.' }

        $fixture = @{ DownloadDir = $null; Ran = $false; FailDownload = $failDownload }
        try {
            & $quickStart
            if ($failDownload) { throw 'The mock failure did not stop the quick start.' }
        } catch {
            if (-not $failDownload -or $_.Exception.Message -cne 'Mock download failed.') { throw }
        }
        if (-not $fixture.DownloadDir -or (Test-Path -LiteralPath $fixture.DownloadDir)) {
            throw 'The quick start did not download into and clean up a temporary directory.'
        }
        if ($fixture.Ran -ne (-not $failDownload)) { throw 'Unexpected bootstrap execution result.' }
    }
} finally {
    Set-ExecutionPolicy -Scope Process -ExecutionPolicy $previousPolicy -Force
}
Write-Host "README Windows quick start passed in PowerShell $($PSVersionTable.PSVersion)."
