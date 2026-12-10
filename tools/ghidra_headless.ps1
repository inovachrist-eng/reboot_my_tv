<#
.SYNOPSIS
    Lance Ghidra analyzeHeadless avec le JDK 25 portable de D:\CODAGE\tools\jdk-25.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]]$GhidraArgs
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$jdkHome = 'D:\CODAGE\tools\jdk-25'
$ghidraHome = 'D:\CODAGE\tools\ghidra'
$headlessBat = Join-Path $ghidraHome 'support\analyzeHeadless.bat'

if (-not (Test-Path (Join-Path $jdkHome 'bin\java.exe'))) {
    throw "JDK 25 introuvable a '$jdkHome'."
}
if (-not (Test-Path $headlessBat)) {
    throw "analyzeHeadless.bat introuvable a '$headlessBat'."
}

$env:JAVA_HOME = $jdkHome
$env:PATH = "$(Join-Path $jdkHome 'bin');$env:PATH"

# Evite le 'pause' de launch.bat quand cmd.exe est appele avec /c depuis PowerShell
"" | & $headlessBat @GhidraArgs
exit $LASTEXITCODE
