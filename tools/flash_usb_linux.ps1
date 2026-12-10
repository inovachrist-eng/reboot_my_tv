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
        $sec = Read-Host "Mot de passe local pour l'utilisateur 'tvbox' (console + sudo)" -AsSecureString
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        try {
            $plain = [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
            $pyHash = @'
import hashlib, secrets, sys
# SHA-512 crypt ($6$) pur Python compatible chpasswd -e (glibc)
B64 = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
def sha512_crypt(pw: str, salt: str) -> str:
    p = pw.encode("utf-8")
    s = salt.encode("ascii")[:16]
    b = hashlib.sha512(p + s + p).digest()
    a_ctx = hashlib.sha512(p + s)
    plen = len(p)
    while plen > 64:
        a_ctx.update(b)
        plen -= 64
    a_ctx.update(b[:plen])
    n = len(p)
    while n > 0:
        a_ctx.update(b if (n & 1) else p)
        n >>= 1
    a = a_ctx.digest()
    dp_ctx = hashlib.sha512()
    for _ in range(len(p)): dp_ctx.update(p)
    dp = dp_ctx.digest()
    p_seq = (dp * ((len(p) // 64) + 1))[:len(p)]
    ds_ctx = hashlib.sha512()
    for _ in range(16 + a[0]): ds_ctx.update(s)
    ds = ds_ctx.digest()
    s_seq = (ds * ((len(s) // 64) + 1))[:len(s)]
    c = a
    for i in range(5000):
        ctx = hashlib.sha512()
        ctx.update(p_seq if (i & 1) else c)
        if i % 3: ctx.update(s_seq)
        if i % 7: ctx.update(p_seq)
        ctx.update(c if (i & 1) else p_seq)
        c = ctx.digest()
    def enc(b2, b1, b0, n):
        v = (b2 << 16) | (b1 << 8) | b0
        return "".join(B64[(v >> (6 * k)) & 0x3f] for k in range(n))
    order = [(0,21,42),(22,43,1),(44,2,23),(3,24,45),(25,46,4),(47,5,26),(6,27,48),(28,49,7),(50,8,29),(9,30,51),(31,52,10),(53,11,32),(12,33,54),(34,55,13),(56,14,35),(15,36,57),(37,58,16),(59,17,38),(18,39,60),(40,61,19),(62,20,41)]
    out = "".join(enc(c[i], c[j], c[k], 4) for i, j, k in order) + enc(0, 0, c[63], 2)
    return f"$6${s.decode('ascii')}${out}"
pw = sys.stdin.read().rstrip("\r\n")
salt = "".join(secrets.choice(B64) for _ in range(16))
print("tvbox:" + sha512_crypt(pw, salt))
'@
            $hashLine = ($plain | & python -c $pyHash).Trim()
            if ($LASTEXITCODE -ne 0 -or $hashLine -notmatch '^tvbox:\$6\$') {
                throw "Echec generation hash SHA-512."
            }
            $hashDest = "$($bootPart.DriveLetter):\tv98_passwd_hash"
            [System.IO.File]::WriteAllText($hashDest, "$hashLine`n", (New-Object System.Text.UTF8Encoding($false)))
            Write-Host "Hash SHA-512 local depose dans $hashDest (applique puis supprime au 1er boot)."
        } finally {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }
    }
}

Write-Host "TERMINE : Cle USB Debian 12 ARM64 TV98 prete !"
