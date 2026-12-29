<#
  Shared helpers for Build-LocalApk.ps1 and Verify-Apk.ps1 (dot-source this file).
  Windows PowerShell 5.1 compatible, ASCII only, no aliases, no hardcoded user paths.
#>
Set-StrictMode -Version 2.0

$script:ToolsDir = $PSScriptRoot
$script:AndroidDir = Split-Path -Parent $script:ToolsDir
$script:RepoRoot = Split-Path -Parent (Split-Path -Parent $script:AndroidDir)
$script:AppPackage = 'app.omniroute.santiago'

function ConvertTo-WindowsArgument {
    # Quote one argument for CreateProcess (CommandLineToArgvW rules), so paths with spaces survive.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    if ($Value.Length -eq 0) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $backslashes = 0
    foreach ($c in $Value.ToCharArray()) {
        if ($c -eq '\') { $backslashes++ }
        elseif ($c -eq '"') {
            [void]$sb.Append([char]'\', 2 * $backslashes + 1)
            [void]$sb.Append('"')
            $backslashes = 0
        }
        else {
            if ($backslashes -gt 0) { [void]$sb.Append([char]'\', $backslashes) }
            [void]$sb.Append($c)
            $backslashes = 0
        }
    }
    if ($backslashes -gt 0) { [void]$sb.Append([char]'\', 2 * $backslashes) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Invoke-Capture {
    # Run an .exe and capture stdout and stderr separately. Does not throw on a non-zero exit code.
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory,
        [int]$TimeoutSeconds = 120
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $quoted = @()
    foreach ($a in $Arguments) { $quoted += (ConvertTo-WindowsArgument $a) }
    $psi.Arguments = ($quoted -join ' ')
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $p = [System.Diagnostics.Process]::Start($psi)
    try {
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
            try { $p.Kill() } catch { }
            throw "Timed out after $TimeoutSeconds s: $FilePath"
        }
        $p.WaitForExit()
        return [pscustomobject]@{
            ExitCode = $p.ExitCode
            StdOut   = $outTask.Result
            StdErr   = $errTask.Result
        }
    }
    finally { $p.Dispose() }
}

function Invoke-Native {
    # Run a native command with output streaming to the console; throw on a non-zero exit code.
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$Arguments = @(),
        [Parameter(Mandatory)][string]$WorkingDirectory
    )
    $global:LASTEXITCODE = 0
    Push-Location -LiteralPath $WorkingDirectory
    try {
        & $FilePath @Arguments | Out-Host
        $code = $LASTEXITCODE
    }
    finally { Pop-Location }
    if ($code -ne 0) {
        throw ("Command failed with exit code {0}: {1} {2}" -f $code, (Split-Path -Leaf $FilePath), ($Arguments -join ' '))
    }
}

function Find-Exe {
    param([Parameter(Mandatory)][string]$Name)
    $cmd = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd) { throw "$Name was not found on PATH." }
    return $cmd.Source
}

function Get-JavaMajor {
    param([Parameter(Mandatory)][string]$JavaExe)
    $r = Invoke-Capture -FilePath $JavaExe -Arguments @('-version') -TimeoutSeconds 30
    $text = $r.StdErr + $r.StdOut
    if ($text -match 'version "(\d+)(?:\.(\d+))?') {
        $major = [int]$Matches[1]
        if ($major -eq 1 -and $Matches[2]) { $major = [int]$Matches[2] }
        return $major
    }
    return 0
}

function Find-JavaHome {
    # Prefer a JDK 17 (what the Gradle build targets), else any JDK 17+. Explicit -Requested wins.
    param([string]$Requested, [int]$Prefer = 17, [int]$Minimum = 17)
    $candidates = @()
    if ($Requested) { $candidates += $Requested }
    else {
        if ($env:SANTIAGO_JAVA_HOME) { $candidates += $env:SANTIAGO_JAVA_HOME }
        if ($env:JAVA_HOME) { $candidates += $env:JAVA_HOME }
        foreach ($root in @((Join-Path $env:ProgramFiles 'Eclipse Adoptium'), (Join-Path $env:ProgramFiles 'Java'), (Join-Path $env:ProgramFiles 'Microsoft'))) {
            if (Test-Path -LiteralPath $root) {
                foreach ($d in (Get-ChildItem -LiteralPath $root -Directory -Filter 'jdk*' | Sort-Object -Property Name -Descending)) { $candidates += $d.FullName }
            }
        }
        $studio = Join-Path $env:ProgramFiles 'Android\Android Studio\jbr'
        if (Test-Path -LiteralPath $studio) { $candidates += $studio }
        foreach ($cmd in @(Get-Command -Name 'java.exe' -CommandType Application -All -ErrorAction SilentlyContinue)) {
            $candidates += (Split-Path -Parent (Split-Path -Parent $cmd.Source))
        }
    }
    $found = @()
    $seen = @{}
    foreach ($c in $candidates) {
        $home1 = $c.TrimEnd('\', '/')
        if ($seen.ContainsKey($home1.ToLowerInvariant())) { continue }
        $seen[$home1.ToLowerInvariant()] = $true
        $exe = Join-Path $home1 'bin\java.exe'
        if (-not (Test-Path -LiteralPath $exe)) { continue }
        $found += [pscustomobject]@{ Home = $home1; Exe = $exe; Major = (Get-JavaMajor $exe) }
    }
    $pick = $found | Where-Object { $_.Major -eq $Prefer } | Select-Object -First 1
    if (-not $pick) { $pick = $found | Where-Object { $_.Major -ge $Minimum } | Select-Object -First 1 }
    if (-not $pick) {
        throw "No JDK $Minimum+ found. Install one, set JAVA_HOME or SANTIAGO_JAVA_HOME, or pass -JavaHome."
    }
    return $pick
}

function Find-AndroidSdk {
    param([string]$Requested)
    $candidates = @()
    if ($Requested) { $candidates += $Requested }
    else {
        if ($env:ANDROID_HOME) { $candidates += $env:ANDROID_HOME }
        if ($env:ANDROID_SDK_ROOT) { $candidates += $env:ANDROID_SDK_ROOT }
        $props = Join-Path $script:AndroidDir 'local.properties'
        if (Test-Path -LiteralPath $props) {
            foreach ($line in (Get-Content -LiteralPath $props)) {
                if ($line -match '^\s*sdk\.dir\s*=\s*(.+?)\s*$') { $candidates += ($Matches[1] -replace '\\(.)', '$1') }
            }
        }
        if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Android\Sdk') }
    }
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath (Join-Path $c 'build-tools'))) { return $c }
    }
    throw 'Android SDK not found. Set ANDROID_HOME, add sdk.dir to apps/android/local.properties, or pass -SdkRoot.'
}

function Get-BuildTools {
    # Newest build-tools folder that has aapt (or aapt2) and apksigner.jar, or the requested version.
    param([Parameter(Mandatory)][string]$SdkRoot, [string]$Version)
    $base = Join-Path $SdkRoot 'build-tools'
    $dirs = @()
    foreach ($d in (Get-ChildItem -LiteralPath $base -Directory)) {
        $v = $null
        if (-not [version]::TryParse($d.Name, [ref]$v)) { continue }
        if ($Version -and $d.Name -ne $Version) { continue }
        $aapt = Join-Path $d.FullName 'aapt.exe'
        $kind = 'aapt'
        if (-not (Test-Path -LiteralPath $aapt)) { $aapt = Join-Path $d.FullName 'aapt2.exe'; $kind = 'aapt2' }
        $jar = Join-Path $d.FullName 'lib\apksigner.jar'
        if ((Test-Path -LiteralPath $aapt) -and (Test-Path -LiteralPath $jar)) {
            $dirs += [pscustomobject]@{ Version = $v; Name = $d.Name; Dir = $d.FullName; Aapt = $aapt; AaptKind = $kind; ApksignerJar = $jar }
        }
    }
    $pick = $dirs | Sort-Object -Property Version -Descending | Select-Object -First 1
    if (-not $pick) { throw "No usable build-tools (aapt + apksigner) in $base." }
    return $pick
}

function Resolve-ApkPath {
    # A file, or a folder (then its newest *.apk).
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Leaf) { return (Resolve-Path -LiteralPath $Path).ProviderPath }
    if (Test-Path -LiteralPath $Path -PathType Container) {
        $newest = Get-ChildItem -LiteralPath $Path -Filter '*.apk' -File | Sort-Object -Property LastWriteTime -Descending | Select-Object -First 1
        if (-not $newest) { throw "No .apk in folder: $Path" }
        return $newest.FullName
    }
    throw "APK not found: $Path"
}

function Get-Sha256 {
    param([Parameter(Mandatory)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-BadgingValue {
    param([string]$Line, [string]$Key)
    if ($Line -match ("\b" + [regex]::Escape($Key) + "='([^']*)'")) { return $Matches[1] }
    return ''
}

function Get-ApkInfo {
    # Package, versions, SDKs and ABIs (aapt badging) plus signer digests (apksigner verify). Throws if it does not verify.
    param(
        [Parameter(Mandatory)][string]$Apk,
        [Parameter(Mandatory)]$BuildTools,
        [Parameter(Mandatory)][string]$JavaExe
    )
    $badge = Invoke-Capture -FilePath $BuildTools.Aapt -Arguments @('dump', 'badging', $Apk)
    if ($badge.ExitCode -ne 0) { throw "$($BuildTools.AaptKind) dump badging failed ($($badge.ExitCode)): $($badge.StdErr.Trim())" }
    $text = $badge.StdOut
    $pkgLine = ''
    foreach ($l in ($text -split "`r?`n")) { if ($l.StartsWith('package:')) { $pkgLine = $l; break } }
    if (-not $pkgLine) { throw "No package line in badging of $Apk" }

    $minSdk = 0; $targetSdk = 0; $label = ''
    if ($text -match "(?m)^sdkVersion:'(\d+)'") { $minSdk = [int]$Matches[1] }
    if ($text -match "(?m)^targetSdkVersion:'(\d+)'") { $targetSdk = [int]$Matches[1] }
    if ($text -match "(?m)^application-label:'([^']*)'") { $label = $Matches[1] }
    $abis = @()
    if ($text -match '(?m)^native-code:\s*(.+)$') {
        foreach ($m in [regex]::Matches($Matches[1], "'([^']+)'")) { $abis += $m.Groups[1].Value }
    }

    $sig = Invoke-Capture -FilePath $JavaExe -Arguments @('-Xmx1024M', '-Xss1m', '-jar', $BuildTools.ApksignerJar, 'verify', '--verbose', '--print-certs', $Apk)
    $sigText = $sig.StdOut + "`n" + $sig.StdErr
    if ($sig.ExitCode -ne 0) { throw "apksigner: APK does not verify ($($sig.ExitCode)): $($sigText.Trim())" }
    $digests = @(); $dns = @(); $schemes = @(); $warnings = @()
    foreach ($m in [regex]::Matches($sigText, 'certificate SHA-256 digest:\s*([0-9a-fA-F]{64})')) { $digests += $m.Groups[1].Value.ToLowerInvariant() }
    foreach ($m in [regex]::Matches($sigText, 'certificate DN:\s*([^\r\n]+)')) { $dns += $m.Groups[1].Value.Trim() }
    foreach ($m in [regex]::Matches($sigText, 'Verified using v([\d.]+) scheme[^:\r\n]*:\s*true')) { $schemes += ('v' + $m.Groups[1].Value) }
    foreach ($m in [regex]::Matches($sigText, '(?m)^WARNING:[^\r\n]*')) { $warnings += $m.Value.Trim() }
    # v1 prints 'Signer #1 certificate ...', v2/v3 print 'V2 Signer: certificate ...': the same signer appears once per scheme.
    $digests = @($digests | Sort-Object -Unique); $dns = @($dns | Sort-Object -Unique)
    if ($digests.Count -eq 0) { throw 'apksigner reported no signer certificate digest.' }

    return [pscustomobject]@{
        Path        = $Apk
        Name        = (Split-Path -Leaf $Apk)
        SizeBytes   = (Get-Item -LiteralPath $Apk).Length
        Sha256      = (Get-Sha256 $Apk)
        Package     = (Get-BadgingValue $pkgLine 'name')
        VersionCode = [int64](Get-BadgingValue $pkgLine 'versionCode')
        VersionName = (Get-BadgingValue $pkgLine 'versionName')
        Label       = $label
        MinSdk      = $minSdk
        TargetSdk   = $targetSdk
        Debuggable  = [bool]($text -match '(?m)^application-debuggable')
        NativeCode  = $abis
        SignerSha256 = $digests
        SignerDn    = $dns
        Schemes     = $schemes
        Warnings    = $warnings
    }
}

function Compare-ApkUpgrade {
    # Would $New install over $Reference as an in-place update? Problems block it; warnings are advice.
    param([Parameter(Mandatory)]$New, [Parameter(Mandatory)]$Reference)
    $problems = @(); $warnings = @()
    if ($New.Package -ne $Reference.Package) {
        $problems += "package differs: new '$($New.Package)' vs reference '$($Reference.Package)'"
    }
    $newSigners = (@($New.SignerSha256) | Sort-Object -Unique) -join ','
    $refSigners = (@($Reference.SignerSha256) | Sort-Object -Unique) -join ','
    if ($newSigners -ne $refSigners) {
        $problems += "signing certificate differs (Android refuses the update): new $newSigners vs reference $refSigners"
    }
    if ($New.VersionCode -lt $Reference.VersionCode) {
        $problems += "versionCode $($New.VersionCode) is lower than the reference $($Reference.VersionCode) (a downgrade)"
    }
    elseif ($New.VersionCode -eq $Reference.VersionCode) {
        $warnings += "versionCode equals the reference ($($New.VersionCode)); only a same-version reinstall, not an upgrade"
    }
    if ($New.MinSdk -gt $Reference.MinSdk) { $warnings += "minSdk rose from $($Reference.MinSdk) to $($New.MinSdk): older devices cannot update" }
    if ($New.TargetSdk -lt $Reference.TargetSdk) { $warnings += "targetSdk fell from $($Reference.TargetSdk) to $($New.TargetSdk)" }
    $lost = @(@($Reference.NativeCode) | Where-Object { @($New.NativeCode) -notcontains $_ })
    if ($lost.Count -gt 0) { $warnings += ('native ABIs missing from the new APK: ' + ($lost -join ', ')) }
    return [pscustomobject]@{ Ok = ($problems.Count -eq 0); Problems = $problems; Warnings = $warnings }
}

function Write-ApkInfo {
    param([Parameter(Mandatory)]$Info, [string]$Title = 'APK')
    $mb = [math]::Round($Info.SizeBytes / 1MB, 1)
    Write-Host ("{0}: {1}" -f $Title, $Info.Path)
    Write-Host ("  size         {0} MB ({1} bytes)" -f $mb, $Info.SizeBytes)
    Write-Host ("  sha256       {0}" -f $Info.Sha256)
    Write-Host ("  package      {0}" -f $Info.Package)
    Write-Host ("  version      {0} ({1})" -f $Info.VersionCode, $Info.VersionName)
    Write-Host ("  sdk          min {0}, target {1}{2}" -f $Info.MinSdk, $Info.TargetSdk, $(if ($Info.Debuggable) { ', DEBUGGABLE' } else { '' }))
    Write-Host ("  abis         {0}" -f $(if (@($Info.NativeCode).Count) { @($Info.NativeCode) -join ' ' } else { '(none)' }))
    Write-Host ("  signer       {0}" -f (@($Info.SignerSha256) -join ', '))
    Write-Host ("  signer DN    {0}" -f (@($Info.SignerDn) -join ' | '))
    Write-Host ("  schemes      {0}" -f (@($Info.Schemes) -join ' '))
    foreach ($w in @($Info.Warnings)) { Write-Host ("  apksigner    {0}" -f $w) }
}

function Write-UpgradeResult {
    param([Parameter(Mandatory)]$Result, [Parameter(Mandatory)]$Reference)
    if ($Result.Ok) { Write-Host ("Upgrade check vs {0}: OK (same package, same signer, newer versionCode)" -f $Reference.Name) }
    else { Write-Host ("Upgrade check vs {0}: FAILED" -f $Reference.Name) }
    foreach ($p in @($Result.Problems)) { Write-Host ("  PROBLEM  {0}" -f $p) }
    foreach ($w in @($Result.Warnings)) { Write-Host ("  warning  {0}" -f $w) }
}
