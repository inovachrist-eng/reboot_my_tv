<#
.SYNOPSIS
    Inventorie, verifie et complete les sauvegardes critiques de la box TV98 (H616).
.DESCRIPTION
    - Ne modifie ni n'ecrase jamais les sauvegardes existantes dans C:\platform-tools.
    - Utilise exclusivement tools\adb_box.ps1.
    - Verifie chaque fichier par SHA-256 contre la partition source sur la box.
    - Copie l'ensemble dans 2 emplacements distincts (volume D: et volume C:).
    - Genere un MANIFEST.json sans donnees sensibles (pas de MAC, serial ni cles).
#>
[CmdletBinding()]
param(
    [string]$PrimaryBackupDir = 'D:\CODAGE\reboot_my_tv\backups\tv98_stock',
    [string]$MirrorBackupDir  = 'C:\Users\jojo\Backups\reboot_my_tv\tv98_stock',
    [string]$RepoManifestPath = 'D:\CODAGE\reboot_my_tv\backups\MANIFEST.json',
    [string]$LegacyDir        = 'C:\platform-tools',
    [switch]$IncludeSuper
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$AdbBox = Join-Path $PSScriptRoot 'adb_box.ps1'

New-Item -ItemType Directory -Force -Path $PrimaryBackupDir | Out-Null
New-Item -ItemType Directory -Force -Path $MirrorBackupDir | Out-Null
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $RepoManifestPath) | Out-Null

function Invoke-BoxShell {
    param([Parameter(Mandatory)][string]$Command)
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $AdbBox shell $Command
    if ($LASTEXITCODE -ne 0) {
        throw "Echec commande ADB shell: $Command"
    }
    return ($out -join "`n").Trim()
}

function Get-BoxSha256 {
    param([Parameter(Mandatory)][string]$RemoteReadCmd)
    $out = Invoke-BoxShell -Command "su 0 sh -c '$RemoteReadCmd | sha256sum'"
    if ($out -match '([0-9a-fA-F]{64})') {
        return $Matches[1].ToUpperInvariant()
    }
    throw "Impossible de lire le SHA-256 distant pour: $RemoteReadCmd (sortie: $out)"
}

function Save-BoxStream {
    param(
        [Parameter(Mandatory)][string]$RemoteReadCmd,
        [Parameter(Mandatory)][string]$DestPath
    )
    if (Test-Path $DestPath) {
        throw "SECURITE: Refus d'ecraser le fichier existant '$DestPath'."
    }
    $tmpPath = "$DestPath.part"
    if (Test-Path $tmpPath) { Remove-Item -Force $tmpPath }

    # Recuperation binaire propre via adb_box.ps1 -RawOutput exec-out
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $remoteExec = "su 0 sh -c `"$RemoteReadCmd`""
    $escapedRemote = $remoteExec -replace '"', '\"'
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$AdbBox`" -RawOutput exec-out `"$escapedRemote`""

    $proc = [System.Diagnostics.Process]::Start($psi)
    $fs = [System.IO.File]::Create($tmpPath)
    try {
        $proc.StandardOutput.BaseStream.CopyTo($fs)
    } finally {
        $fs.Dispose()
    }
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    if ($proc.ExitCode -ne 0) {
        Remove-Item -Force $tmpPath -ErrorAction SilentlyContinue
        throw "Echec extraction vers $DestPath (exit=$($proc.ExitCode)): $stderr"
    }

    Move-Item -Path $tmpPath -Destination $DestPath
}

function Sync-MirrorCopy {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$MirrorDir,
        [Parameter(Mandatory)][string]$ExpectedSha256
    )
    $dest = Join-Path $MirrorDir (Split-Path -Leaf $SourcePath)
    if (-not (Test-Path $dest)) {
        Copy-Item -Path $SourcePath -Destination $dest
    }
    $mirrorSha = (Get-FileHash -Path $dest -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($mirrorSha -ne $ExpectedSha256) {
        throw "INTEGRITE MIROIR ECHOUEE pour $dest : attendu $ExpectedSha256, obtenu $mirrorSha"
    }
}

# Table complete des sauvegardes critiques
$Specs = @(
    # --- Deja existantes dans C:\platform-tools (ne jamais ecraser) ---
    [ordered]@{ Name = 'tv98-boot0.img';         Partition = 'mmcblk0boot0'; StartSector = 0;        ExpectedBytes = 4194304;   ReadCmd = 'cat /dev/block/mmcblk0boot0';              Legacy = 'tv98-boot0.img';      Method = 'legacy-verified-sha256' },
    [ordered]@{ Name = 'tv98-boot1.img';         Partition = 'mmcblk0boot1'; StartSector = 0;        ExpectedBytes = 4194304;   ReadCmd = 'cat /dev/block/mmcblk0boot1';              Legacy = 'tv98-boot1.img';      Method = 'legacy-verified-sha256' },
    [ordered]@{ Name = 'tv98-bootloader.img';    Partition = 'mmcblk0p1';    StartSector = 73728;    ExpectedBytes = 33554432;  ReadCmd = 'cat /dev/block/by-name/bootloader';        Legacy = 'tv98-bootloader.img'; Method = 'legacy-verified-sha256' },
    [ordered]@{ Name = 'tv98-env.img';           Partition = 'mmcblk0p2';    StartSector = 139264;   ExpectedBytes = 16777216;  ReadCmd = 'cat /dev/block/by-name/env';               Legacy = 'tv98-env.img';        Method = 'legacy-verified-sha256' },
    [ordered]@{ Name = 'tv98-boot.img';          Partition = 'mmcblk0p3';    StartSector = 172032;   ExpectedBytes = 33554432;  ReadCmd = 'cat /dev/block/by-name/boot';              Legacy = 'tv98-boot.img';       Method = 'legacy-verified-sha256' },
    [ordered]@{ Name = 'tv98-recovery.img';      Partition = 'mmcblk0p6';    StartSector = 4464640;  ExpectedBytes = 33554432;  ReadCmd = 'cat /dev/block/by-name/recovery';          Legacy = 'tv98-recovery.img';   Method = 'legacy-verified-sha256' },
    [ordered]@{ Name = 'tv98-vbmeta.img';        Partition = 'mmcblk0p8';    StartSector = 6627328;  ExpectedBytes = 16777216;  ReadCmd = 'cat /dev/block/by-name/vbmeta';            Legacy = 'tv98-vbmeta.img';     Method = 'legacy-verified-sha256' },
    [ordered]@{ Name = 'tv98-running.dtb';       Partition = 'sysfs-fdt';    StartSector = $null;    ExpectedBytes = 129408;    ReadCmd = 'cat /sys/firmware/fdt';                    Legacy = 'tv98-running.dtb';    Method = 'legacy-verified-sha256' },

    # --- Manquantes ou a completer proprement ---
    [ordered]@{ Name = 'tv98-preboot-clean.img'; Partition = 'mmcblk0-raw-0..36MiB'; StartSector = 0;        ExpectedBytes = 37748736;  ReadCmd = 'dd if=/dev/block/mmcblk0 bs=1048576 count=36 2>/dev/null'; Legacy = $null; Method = 'adb-exec-out-dd-clean' },
    [ordered]@{ Name = 'tv98-gpt-backup.img';    Partition = 'mmcblk0-gpt-backup';   StartSector = 30777310; ExpectedBytes = 17408;     ReadCmd = 'dd if=/dev/block/mmcblk0 bs=512 skip=30777310 count=34 2>/dev/null'; Legacy = $null; Method = 'adb-exec-out-dd-clean' },
    [ordered]@{ Name = 'tv98-misc.img';          Partition = 'mmcblk0p5';    StartSector = 4431872;  ExpectedBytes = 16777216;  ReadCmd = 'cat /dev/block/by-name/misc';              Legacy = $null; Method = 'adb-exec-out-cat' },
    [ordered]@{ Name = 'tv98-vbmeta_system.img'; Partition = 'mmcblk0p9';    StartSector = 6660096;  ExpectedBytes = 16777216;  ReadCmd = 'cat /dev/block/by-name/vbmeta_system';     Legacy = $null; Method = 'adb-exec-out-cat' },
    [ordered]@{ Name = 'tv98-vbmeta_vendor.img'; Partition = 'mmcblk0p10';   StartSector = 6692864;  ExpectedBytes = 16777216;  ReadCmd = 'cat /dev/block/by-name/vbmeta_vendor';     Legacy = $null; Method = 'adb-exec-out-cat' },
    [ordered]@{ Name = 'tv98-metadata.img';      Partition = 'mmcblk0p11';   StartSector = 6725632;  ExpectedBytes = 16777216;  ReadCmd = 'cat /dev/block/by-name/metadata';          Legacy = $null; Method = 'adb-exec-out-cat' },
    [ordered]@{ Name = 'tv98-private.img';       Partition = 'mmcblk0p12';   StartSector = 6758400;  ExpectedBytes = 16777216;  ReadCmd = 'cat /dev/block/by-name/private';           Legacy = $null; Method = 'adb-exec-out-cat' },
    [ordered]@{ Name = 'tv98-frp.img';           Partition = 'mmcblk0p13';   StartSector = 6791168;  ExpectedBytes = 524288;    ReadCmd = 'cat /dev/block/by-name/frp';               Legacy = $null; Method = 'adb-exec-out-cat' },
    [ordered]@{ Name = 'tv98-media_data.img';    Partition = 'mmcblk0p15';   StartSector = 6823936;  ExpectedBytes = 16777216;  ReadCmd = 'cat /dev/block/by-name/media_data';        Legacy = $null; Method = 'adb-exec-out-cat' },
    [ordered]@{ Name = 'tv98-reserve0.img';      Partition = 'mmcblk0p16';   StartSector = 6856704;  ExpectedBytes = 16777216;  ReadCmd = 'cat /dev/block/by-name/Reserve0';          Legacy = $null; Method = 'adb-exec-out-cat' }
)

if ($IncludeSuper) {
    $Specs += [ordered]@{ Name = 'tv98-super.img'; Partition = 'mmcblk0p4'; StartSector = 237568; ExpectedBytes = 2147483648; ReadCmd = 'cat /dev/block/by-name/super'; Legacy = $null; Method = 'adb-exec-out-cat' }
}

$entries = @()
foreach ($spec in $Specs) {
    $primaryPath = Join-Path $PrimaryBackupDir $spec.Name
    $legacyPath = if ($spec.Legacy) { Join-Path $LegacyDir $spec.Legacy } else { $null }

    Write-Host ">> Traitement $($spec.Name) ($($spec.Partition))..."

    if (-not (Test-Path $primaryPath)) {
        if ($legacyPath -and (Test-Path $legacyPath)) {
            Copy-Item -Path $legacyPath -Destination $primaryPath
            Write-Host "   Copie depuis sauvegarde existante: $legacyPath"
        } else {
            Write-Host "   Extraction depuis la box..."
            Save-BoxStream -RemoteReadCmd $spec.ReadCmd -DestPath $primaryPath
        }
    } else {
        Write-Host "   Deja present localement (non ecrase)."
    }

    $fi = Get-Item -Path $primaryPath
    if ($fi.Length -ne $spec.ExpectedBytes) {
        throw "TAILLE INVALIDE pour $($spec.Name): attendu $($spec.ExpectedBytes) o, obtenu $($fi.Length) o"
    }

    $localSha = (Get-FileHash -Path $primaryPath -Algorithm SHA256).Hash.ToUpperInvariant()
    $remoteSha = Get-BoxSha256 -RemoteReadCmd $spec.ReadCmd
    if ($localSha -ne $remoteSha) {
        throw "SHA-256 MISMATCH pour $($spec.Name): local=$localSha vs box=$remoteSha"
    }

    Sync-MirrorCopy -SourcePath $primaryPath -MirrorDir $MirrorBackupDir -ExpectedSha256 $localSha

    $entries += [ordered]@{
        filename       = $spec.Name
        partition      = $spec.Partition
        start_sector   = $spec.StartSector
        size_bytes     = $fi.Length
        sha256         = $localSha
        verified_live  = $true
        captured_at    = $fi.LastWriteTimeUtc.ToString('o')
        method         = $spec.Method
    }
    Write-Host "   OK ($($fi.Length) o | SHA256=$($localSha.Substring(0,16))...)"
}

$manifest = [ordered]@{
    schema_version    = 1
    device_soc        = 'Allwinner H616 (sun50iw9p1)'
    emmc_total_sectors = 30777344
    sector_size_bytes = 512
    generated_at_utc  = (Get-Date).ToUniversalTime().ToString('o')
    note              = 'Manifest sans donnees sensibles (aucun serial, adresse MAC ou cle DRM). Les dumps binaires sont conserves localement dans 2 emplacements hors Git.'
    excluded_large_partitions = @(
        [ordered]@{ partition = 'mmcblk0p4 (super)'; size_bytes = 2147483648; reason = 'A sauvegarder avant toute ecriture eMMC (-IncludeSuper)' },
        [ordered]@{ partition = 'mmcblk0p7 (cache)'; size_bytes = 1073741824; reason = 'Recree automatiquement par recovery' },
        [ordered]@{ partition = 'mmcblk0p14 (empty)'; size_bytes = 16252928; reason = 'Partition vide' },
        [ordered]@{ partition = 'mmcblk0p17 (UDISK)'; size_bytes = 12230573056; reason = 'Userdata Android, recree par factory reset' }
    )
    files             = $entries
}

$json = $manifest | ConvertTo-Json -Depth 5
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $PrimaryBackupDir 'MANIFEST.json'), $json, $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $MirrorBackupDir 'MANIFEST.json'), $json, $utf8NoBom)
[System.IO.File]::WriteAllText($RepoManifestPath, $json, $utf8NoBom)

Write-Host ""
Write-Host "TERMINE : $($entries.Count) fichiers verifies (taille + SHA-256 live) et copies dans 2 emplacements."
Write-Host "  Emplacement 1 : $PrimaryBackupDir"
Write-Host "  Emplacement 2 : $MirrorBackupDir"
Write-Host "  Manifest Git  : $RepoManifestPath"
