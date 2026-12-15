<#
.SYNOPSIS
    Decompresse et flashe l'image Debian 12 ARM64 TV98 sur une cle USB (jamais le disque systeme).
.DESCRIPTION
    - Verifie strictement que le disque cible est un peripherique USB (< 128 Go) et jamais Disk 0.
    - Decompresse tv98-debian-arm64-usb.img.xz (via Python lzma integre).
    - Ecrit l'image brute sur \\.\PhysicalDrive<N> (necessite elevation Administrateur).
    - Copie la cle SSH publique locale dans TV98BOOT:\ssh_authorized_keys.
    - Si -SetLocalPassword est fourni (recommande V1), demande un mot de passe local (masque),
      genere un hash SHA-512 ($6$) en memoire et l'ecrit dans TV98BOOT:\tv98_passwd_hash
      (importe puis supprime au 1er boot par tv98-firstboot.sh).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [int]$DiskNumber,

    [string]$ImageXzPath = 'D:\CODAGE\reboot_my_tv\scratch_re\usb_dist\tv98-debian-arm64-usb.img.xz',

    [string]$SshPubKeyPath = "$env:USERPROFILE\.ssh\id_ed25519.pub",

    [switch]$SetLocalPassword,

    [string]$WifiSsid = '',

    [string]$WifiPassword = '',

    [switch]$CopyStockFirmware,

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($DiskNumber -le 0) {
    throw "SECURITE: Refus absolu d'ecrire sur le disque $DiskNumber (disque systeme)."
}

$disk = Get-Disk -Number $DiskNumber -ErrorAction Stop
if ($disk.BusType -ne 'USB') {
    throw "SECURITE: Le disque $DiskNumber ($($disk.FriendlyName)) n'est PAS un disque USB (BusType=$($disk.BusType))."
}
if ($disk.Size -gt 128GB) {
    throw "SECURITE: Le disque $DiskNumber depasse 128 Go ($([math]::Round($disk.Size/1GB,2)) Go) — securite anti-erreur disque externe."
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
    throw "Droits Administrateur requis pour ecrire sur \\.\PhysicalDrive$DiskNumber. Relancez PowerShell en Administrateur."
}

if (-not (Test-Path $ImageXzPath)) {
    throw "Image compressee introuvable : $ImageXzPath"
}

$rawImgPath = $ImageXzPath -replace '\.xz$', ''
if (-not (Test-Path $rawImgPath)) {
    Write-Host "Decompression de $ImageXzPath vers $rawImgPath..."
    & python -c "import lzma, shutil, sys; shutil.copyfileobj(lzma.open(sys.argv[1], 'rb'), open(sys.argv[2], 'wb'), 4*1024*1024)" $ImageXzPath $rawImgPath
    if ($LASTEXITCODE -ne 0) { throw "Echec decompression .img.xz" }
}

if (-not $Force) {
    Write-Host "Cible : Disk $DiskNumber - $($disk.FriendlyName) ($([math]::Round($disk.Size/1GB,2)) Go, USB)"
    throw "Ajoutez -Force pour confirmer l'effacement complet du disque USB $DiskNumber."
}

Write-Host "Nettoyage des partitions existantes sur Disk $DiskNumber..."
Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue | Remove-Partition -Confirm:$false -ErrorAction SilentlyContinue
Set-Disk -Number $DiskNumber -IsOffline $false -ErrorAction SilentlyContinue

Write-Host "Ecriture brute de $rawImgPath sur \\.\PhysicalDrive$DiskNumber..."
$src = [System.IO.File]::OpenRead($rawImgPath)
$dst = [System.IO.File]::Open("\\.\PhysicalDrive$DiskNumber", [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
try {
    $buf = New-Object byte[] (4MB)
    $total = $src.Length
    $written = 0L
    while (($read = $src.Read($buf, 0, $buf.Length)) -gt 0) {
        $dst.Write($buf, 0, $read)
        $written += $read
        if (($written % 104857600) -eq 0 -or $written -eq $total) {
            $pct = [math]::Round(($written * 100.0) / $total, 1)
            Write-Host "  Progression : $pct% ($([math]::Round($written/1MB,0)) / $([math]::Round($total/1MB,0)) Mio)"
        }
    }
    $dst.Flush()
} finally {
    $dst.Dispose()
    $src.Dispose()
}

Write-Host "Relecture de la table de partitions..."
Update-Disk -Number $DiskNumber
Start-Sleep -Seconds 3

$bootPart = Get-Partition -DiskNumber $DiskNumber | Where-Object { $_.PartitionNumber -eq 1 } | Select-Object -First 1
if ($bootPart -and -not $bootPart.DriveLetter) {
    $bootPart | Add-PartitionAccessPath -AssignDriveLetter
    Start-Sleep -Seconds 2
    $bootPart = Get-Partition -DiskNumber $DiskNumber | Where-Object { $_.PartitionNumber -eq 1 } | Select-Object -First 1
}

if ($bootPart -and $bootPart.DriveLetter) {
    if (Test-Path $SshPubKeyPath) {
        $sshDest = "$($bootPart.DriveLetter):\ssh_authorized_keys"
        Copy-Item -Path $SshPubKeyPath -Destination $sshDest -Force
        Write-Host "Cle SSH publique copiee dans $sshDest (import auto au 1er boot)."
    }

    if ($SetLocalPassword) {
        $hashScript = Join-Path $PSScriptRoot 'gen_passwd_hash.py'
        $hashDest = "$($bootPart.DriveLetter):\tv98_passwd_hash"
        & python $hashScript --user inova --out $hashDest
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $hashDest)) {
            throw "Echec generation hash SHA-512 dans $hashDest."
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($WifiSsid)) {
        $wifiUuid = [guid]::NewGuid().ToString()
        $wifiDest = "$($bootPart.DriveLetter):\tv98_wifi.nmconnection"
        $wifiContent = @"
[connection]
id=tv98-wifi
uuid=$wifiUuid
type=wifi
autoconnect=true
autoconnect-priority=100

[wifi]
mode=infrastructure
ssid=$WifiSsid

[wifi-security]
key-mgmt=wpa-psk
psk=$WifiPassword

[ipv4]
method=auto

[ipv6]
method=auto
"@ -replace "`r`n", "`n"
        [IO.File]::WriteAllText($wifiDest, $wifiContent + "`n", (New-Object System.Text.UTF8Encoding($false)))
        Write-Host "Profil Wi-Fi '$WifiSsid' (priorite 100) enregistre dans $wifiDest (importe puis supprime au 1er boot)."
    }

    if ($CopyStockFirmware) {
        $fwSrc = 'D:\CODAGE\reboot_my_tv\backups\tv98_stock\vendor_firmware\firmware'
        if (Test-Path $fwSrc) {
            $fwDst = "$($bootPart.DriveLetter):\tv98_firmware"
            New-Item -ItemType Directory -Path $fwDst -Force | Out-Null
            $copied = 0
            Get-ChildItem -Path $fwSrc -File | Where-Object { $_.Name -match '^(SWT6621|EA6621|EA6521|SEEKWAVE)' } | ForEach-Object {
                Copy-Item -Path $_.FullName -Destination $fwDst -Force
                $copied++
            }
            Write-Host "Firmwares stock Wi-Fi/BT copies ($copied fichiers) dans $fwDst."
        }
    }
}

Write-Host "TERMINE : Cle USB Debian 12 ARM64 TV98 prete !"
