<#
.SYNOPSIS
  Read-only check of an APK: aapt badging, apksigner signature, SHA-256, optional upgrade check.
.DESCRIPTION
  Prints package, versionCode/versionName, SDK levels, ABIs and signer certificate digests.
  With -ReferenceApk it also checks that the APK would install over the reference as an update
  (same package, same signing certificate, versionCode not lower). Exit code 0 = all good, 1 = any problem.
  Nothing is written or modified.
.PARAMETER Apk
  APK file, or a folder (its newest *.apk is used).
.PARAMETER ReferenceApk
  Previously installed/distributed APK (or folder) to compare against.
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File apps\android\tools\Verify-Apk.ps1 apps\android\build\deliveries -ReferenceApk apps\android\build\checkpoints
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][string]$Apk,
    [string]$ReferenceApk,
    [string]$ExpectedPackage = 'app.omniroute.santiago',
    [string]$SdkRoot,
    [string]$BuildToolsVersion,
    [string]$JavaHome,
    [switch]$PassThru
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ApkTools.ps1')

try {
    $sdk = Find-AndroidSdk -Requested $SdkRoot
    $bt = Get-BuildTools -SdkRoot $sdk -Version $BuildToolsVersion
    $java = Find-JavaHome -Requested $JavaHome -Minimum 8
    Write-Host ("build-tools {0} ({1}), java {2}" -f $bt.Name, $bt.AaptKind, $java.Major)

    $apkPath = Resolve-ApkPath $Apk
    $info = Get-ApkInfo -Apk $apkPath -BuildTools $bt -JavaExe $java.Exe
    Write-ApkInfo -Info $info -Title 'APK'

    $failed = $false
    if ($ExpectedPackage -and $info.Package -ne $ExpectedPackage) {
        Write-Host ("PROBLEM  package is '{0}', expected '{1}'" -f $info.Package, $ExpectedPackage)
        $failed = $true
    }
    if ($info.Debuggable) { Write-Host 'warning  APK is debuggable'}

    $cmp = $null
    if ($ReferenceApk) {
        $refPath = Resolve-ApkPath $ReferenceApk
        $ref = Get-ApkInfo -Apk $refPath -BuildTools $bt -JavaExe $java.Exe
        Write-Host ''
        Write-ApkInfo -Info $ref -Title 'Reference'
        Write-Host ''
        $cmp = Compare-ApkUpgrade -New $info -Reference $ref
        Write-UpgradeResult -Result $cmp -Reference $ref
        if (-not $cmp.Ok) { $failed = $true }
    }

    if ($PassThru) { [pscustomobject]@{ Apk = $info; Upgrade = $cmp; Ok = (-not $failed) } }
    if ($failed) { Write-Host 'RESULT: FAILED'; exit 1 }
    Write-Host 'RESULT: OK'
    exit 0
}
catch {
    Write-Host ('ERROR: ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
