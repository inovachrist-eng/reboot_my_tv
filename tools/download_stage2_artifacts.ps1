<#
.SYNOPSIS
    Telecharge et verifie par SHA-256 les artefacts Stage-2 construits par GitHub Actions.
#>
[CmdletBinding()]
param(
    [string]$RunId,
    [string]$Branch = 'feature/jalon1-boot-usb-sd-emmc',
    [string]$DestDir = 'D:\CODAGE\reboot_my_tv\scratch_re\stage2_dist'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $RunId) {
    $RunId = (& gh run list --branch $Branch --workflow 'build-stage2.yml' --status success --limit 1 --json databaseId --jq '.[0].databaseId').Trim()
    if (-not $RunId) {
        throw "Aucun build Stage-2 reussi trouve sur la branche '$Branch'."
    }
}

if (Test-Path $DestDir) {
    Remove-Item -Recurse -Force $DestDir
}
New-Item -ItemType Directory -Force -Path $DestDir | Out-Null

Write-Host "Telechargement des artefacts Stage-2 depuis le run #$RunId..."
& gh run download $RunId -n 'tv98-stage2-build' -D $DestDir
if ($LASTEXITCODE -ne 0) {
    throw "Echec gh run download pour le run $RunId"
}

$sumsFile = Join-Path $DestDir 'SHA256SUMS.txt'
if (-not (Test-Path $sumsFile)) {
    throw "SHA256SUMS.txt introuvable dans $DestDir"
}

foreach ($line in Get-Content $sumsFile) {
    if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
        $expected = $Matches[1].ToUpperInvariant()
        $fname = $Matches[2].Trim()
        $fpath = Join-Path $DestDir $fname
        $actual = (Get-FileHash -Path $fpath -Algorithm SHA256).Hash.ToUpperInvariant()
        if ($actual -ne $expected) {
            throw "SHA-256 MISMATCH sur $fname !"
        }
        $sz = (Get-Item $fpath).Length
        Write-Host "  OK : $fname ($sz o | SHA256=$($actual.Substring(0,16))...)"
    }
}

Write-Host "Artefacts Stage-2 verifies et prets dans : $DestDir"
