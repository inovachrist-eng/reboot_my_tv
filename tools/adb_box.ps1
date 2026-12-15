<#
.SYNOPSIS
    Wrapper ADB securise pour la box Android TV Allwinner H616 (TV98).
.DESCRIPTION
    Impose l'utilisation explicite de -s <cible>, bloque strictement le telephone
    personnel (configurable dans tools/adb_local.json, non suivi par Git) ainsi que
    tout peripherique USB local, verifie l'identite materielle de la box avant
    execution, et gere la decouverte IP + retry avec delai croissant.
    Ne lance JAMAIS 'adb kill-server' pour ne pas perturber scrcpy.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]]$AdbArgs,

    [string]$Target,

    [switch]$CheckOnly,

    [switch]$Discover,

    [int]$MaxRetries = 3,

    [int]$InitialDelaySeconds = 2,

    [switch]$RawOutput
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# === Constantes de securite ===
$script:AdbExe = 'C:\platform-tools\adb.exe'
$script:LocalConfigFile = Join-Path $PSScriptRoot 'adb_local.json'
$script:ForbiddenSerials = @()
$script:ExpectedSerial = ''
if (Test-Path $script:LocalConfigFile) {
    try {
        $localCfg = Get-Content -Raw -Path $script:LocalConfigFile | ConvertFrom-Json
        if ($localCfg.ForbiddenSerials) { $script:ForbiddenSerials = @($localCfg.ForbiddenSerials) }
        if ($localCfg.ExpectedSerial)   { $script:ExpectedSerial = [string]$localCfg.ExpectedSerial }
    } catch {
        Write-Verbose "Config locale adb_local.json ignoree: $_"
    }
}
if ($env:TV98_FORBIDDEN_SERIALS) {
    $script:ForbiddenSerials += ($env:TV98_FORBIDDEN_SERIALS -split ',' | Where-Object { $_ })
}
if ($env:TV98_EXPECTED_SERIAL) {
    $script:ExpectedSerial = $env:TV98_EXPECTED_SERIAL
}
$script:ForbiddenCommands = @('kill-server', 'start-server', 'reconnect')
$script:ExpectedHardwarePatterns = @('sun50iw9', 'sun50iw9p1', 'h616', 'allwinner')
$script:DefaultTarget = '192.168.1.23:5555'
$script:StateFile = Join-Path $PSScriptRoot 'box_state.json'

function Assert-SafeTarget {
    param([Parameter(Mandatory)][string]$Candidate)

    foreach ($forbidden in $script:ForbiddenSerials) {
        if ($Candidate -imatch [regex]::Escape($forbidden)) {
            throw "BLOQUE [SECURITE]: La cible '$Candidate' correspond au telephone personnel interdit ($forbidden). Operation annulee."
        }
    }

    # La box est toujours ciblee en TCP (IP:port), jamais en USB nu
    if ($Candidate -notmatch '^\d{1,3}(\.\d{1,3}){3}:\d+$') {
        throw "BLOQUE [SECURITE]: La cible '$Candidate' n'est pas une adresse TCP IP:PORT valide. Les appareils USB locaux sont interdits pour proteger le telephone."
    }
}

function Assert-SafeArgument {
    param([string[]]$Arguments)

    if (-not $Arguments) { return }

    foreach ($arg in $Arguments) {
        foreach ($forbidden in $script:ForbiddenSerials) {
            if ($arg -imatch [regex]::Escape($forbidden)) {
                throw "BLOQUE [SECURITE]: Reference au telephone personnel ($forbidden) detectee dans les arguments."
            }
        }
        if ($arg -eq '-s' -or $arg -eq '-d' -or $arg -eq '-e') {
            throw "BLOQUE [SECURITE]: Ne passez pas '$arg' manuellement ; utilisez -Target."
        }
    }

    $firstCmd = ($Arguments | Where-Object { $_ -and -not $_.StartsWith('-') } | Select-Object -First 1)
    if ($firstCmd -and ($script:ForbiddenCommands -contains $firstCmd.ToLowerInvariant())) {
        throw "BLOQUE [SECURITE]: La commande '$firstCmd' est interdite car elle peut interrompre scrcpy sur le telephone personnel."
    }
}

function Get-SavedBoxState {
    if (Test-Path $script:StateFile) {
        try {
            return (Get-Content -Raw -Path $script:StateFile | ConvertFrom-Json)
        } catch {
            return $null
        }
    }
    return $null
}

function Save-BoxState {
    param(
        [Parameter(Mandatory)][string]$BoxTarget,
        [hashtable]$Identity
    )

    $state = [ordered]@{
        target       = $BoxTarget
        lastVerified = (Get-Date).ToString('o')
        identity     = $Identity
    }
    $json = $state | ConvertTo-Json -Depth 4
    [System.IO.File]::WriteAllText($script:StateFile, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-ConnectedTcpTarget {
    $lines = & $script:AdbExe devices 2>$null
    $targets = @()
    foreach ($line in $lines) {
        if ($line -match '^(\d{1,3}(?:\.\d{1,3}){3}:\d+)\s+device\b') {
            $cand = $Matches[1]
            if ($script:ForbiddenSerials -notcontains $cand) {
                $targets += $cand
            }
        }
    }
    return $targets
}

function Test-BoxIdentity {
    param([Parameter(Mandatory)][string]$Candidate)

    Assert-SafeTarget -Candidate $Candidate

    $cmd = 'echo SERIAL=$(getprop ro.serialno); echo HW=$(getprop ro.hardware); echo PLAT=$(getprop ro.board.platform); echo MODEL=$(getprop ro.product.model); echo MFR=$(getprop ro.product.manufacturer); echo BOARD=$(getprop ro.product.board); echo DEVICE=$(getprop ro.product.device); echo COMPAT=$(tr ''\0'' '','' < /proc/device-tree/compatible 2>/dev/null)'
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $out = & $script:AdbExe -s $Candidate shell $cmd 2>&1
    $ec = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    if ($ec -ne 0) {
        return $null
    }

    $props = @{}
    foreach ($line in ($out -split "`r?`n")) {
        if ($line -match '^([A-Z]+)=(.*)$') {
            $props[$Matches[1]] = $Matches[2].Trim()
        }
    }

    if ($props['SERIAL'] -and ($script:ForbiddenSerials -contains $props['SERIAL'])) {
        throw "BLOQUE [SECURITE]: L'appareil a '$Candidate' repond avec le serial du telephone personnel ($($props['SERIAL'])) !"
    }

    $serialOk = ($props['SERIAL'] -eq $script:ExpectedSerial)
    $hwBlob = "$($props['HW']) $($props['PLAT']) $($props['COMPAT'])".ToLowerInvariant()
    $hwOk = $false
    foreach ($pat in $script:ExpectedHardwarePatterns) {
        if ($hwBlob -like "*$pat*") {
            $hwOk = $true
            break
        }
    }

    if ($serialOk -or $hwOk) {
        $props['VERIFIED_BY'] = if ($serialOk -and $hwOk) { 'serial+hardware' } elseif ($serialOk) { 'serial' } else { 'hardware' }
        return $props
    }

    return $null
}

function Find-BoxOnSubnet {
    param([int]$Port = 5555, [int]$TimeoutMs = 250)

    $subnets = @()
    try {
        $ips = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -match '^(192\.168\.|10\.|172\.(1[6-9]|2[0-9]|3[0-1])\.)' -and $_.PrefixOrigin -ne 'WellKnown' }
        foreach ($ip in $ips) {
            $octets = $ip.IPAddress.Split('.')
            if ($octets.Count -eq 4) {
                $prefix = "$($octets[0]).$($octets[1]).$($octets[2])"
                if ($subnets -notcontains $prefix) { $subnets += $prefix }
            }
        }
    } catch {
        $subnets = @('192.168.1')
    }
    if (-not $subnets) { $subnets = @('192.168.1') }

    $openTargets = @()
    foreach ($prefix in $subnets) {
        $tasks = @()
        for ($i = 1; $i -le 254; $i++) {
            $ipAddr = "$prefix.$i"
            $client = New-Object System.Net.Sockets.TcpClient
            $async = $client.BeginConnect($ipAddr, $Port, $null, $null)
            $tasks += [pscustomobject]@{ IP = $ipAddr; Client = $client; Async = $async }
        }

        Start-Sleep -Milliseconds $TimeoutMs

        foreach ($t in $tasks) {
            try {
                if ($t.Async.IsCompleted -and $t.Client.Connected) {
                    $t.Client.EndConnect($t.Async)
                    $openTargets += "$($t.IP):$Port"
                }
            } catch {
                Write-Verbose "Port ferme/refuse sur $($t.IP): $_"
            } finally {
                $t.Client.Close()
            }
        }
    }

    foreach ($cand in $openTargets) {
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        & $script:AdbExe connect $cand 2>&1 | Out-Null
        $ErrorActionPreference = $prevEap
        $id = Test-BoxIdentity -Candidate $cand
        if ($id) {
            return [pscustomobject]@{ Target = $cand; Identity = $id }
        }
    }

    return $null
}

function Resolve-VerifiedBox {
    param(
        [string]$PreferredTarget,
        [switch]$ForceDiscover,
        [int]$Retries,
        [int]$DelaySeconds
    )

    $saved = Get-SavedBoxState
    $candidates = @()
    if ($PreferredTarget) { $candidates += $PreferredTarget }
    if ($saved -and $saved.target -and ($candidates -notcontains $saved.target)) { $candidates += $saved.target }
    if ($candidates -notcontains $script:DefaultTarget) { $candidates += $script:DefaultTarget }

    $delay = $DelaySeconds
    for ($attempt = 1; $attempt -le $Retries; $attempt++) {
        if (-not $ForceDiscover) {
            # 1. Verifier les cibles TCP deja connectees
            $connected = Get-ConnectedTcpTarget
            foreach ($cand in ($candidates + ($connected | Where-Object { $candidates -notcontains $_ }))) {
                Assert-SafeTarget -Candidate $cand
                if ($connected -notcontains $cand) {
                    $prevEap = $ErrorActionPreference
                    $ErrorActionPreference = 'Continue'
                    & $script:AdbExe connect $cand 2>&1 | Out-Null
                    $ErrorActionPreference = $prevEap
                }
                $id = Test-BoxIdentity -Candidate $cand
                if ($id) {
                    Save-BoxState -BoxTarget $cand -Identity $id
                    return [pscustomobject]@{ Target = $cand; Identity = $id }
                }
            }
        }

        # 2. Scan reseau TCP:5555 si demande ou si cibles connues indisponibles
        $found = Find-BoxOnSubnet
        if ($found) {
            Save-BoxState -BoxTarget $found.Target -Identity $found.Identity
            return $found
        }

        if ($attempt -lt $Retries) {
            Write-Warning "Box H616 indisponible (tentative $attempt/$Retries). Nouvelle tentative dans ${delay}s..."
            Start-Sleep -Seconds $delay
            $delay = [Math]::Min($delay * 2, 30)
        }
    }

    throw "Box Allwinner H616 introuvable apres $Retries tentative(s). Aucun basculement vers un autre appareil ADB."
}

# === Execution principale ===
# Les controles de securite passent TOUJOURS en premier (meme avant la verification d'adb.exe)
if ($Target) {
    Assert-SafeTarget -Candidate $Target
}
Assert-SafeArgument -Arguments $AdbArgs

if (-not (Test-Path $script:AdbExe)) {
    throw "adb.exe introuvable a '$script:AdbExe'."
}

$box = Resolve-VerifiedBox -PreferredTarget $Target -ForceDiscover:$Discover -Retries $MaxRetries -DelaySeconds $InitialDelaySeconds

if ($CheckOnly -or (-not $AdbArgs -or $AdbArgs.Count -eq 0)) {
    [pscustomobject]@{
        Target       = $box.Target
        Serial       = $box.Identity['SERIAL']
        Hardware     = $box.Identity['HW']
        Platform     = $box.Identity['PLAT']
        Model        = $box.Identity['MODEL']
        Manufacturer = $box.Identity['MFR']
        Board        = $box.Identity['BOARD']
        Device       = $box.Identity['DEVICE']
        Compatible   = $box.Identity['COMPAT']
        VerifiedBy   = $box.Identity['VERIFIED_BY']
    } | Format-List
    exit 0
}

if ($RawOutput) {
    # Mode binaire propre (ex: exec-out) sans alterer stdout
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:AdbExe
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $allArgs = @('-s', $box.Target) + $AdbArgs
    $escaped = $allArgs | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }
    $psi.Arguments = ($escaped -join ' ')
    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = [Console]::OpenStandardOutput()
    $proc.StandardOutput.BaseStream.CopyTo($stdout)
    $stdout.Flush()
    $stderrText = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    if ($stderrText) { [Console]::Error.Write($stderrText) }
    exit $proc.ExitCode
}

& $script:AdbExe -s $box.Target @AdbArgs
exit $LASTEXITCODE
