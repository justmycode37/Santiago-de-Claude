<#
.SYNOPSIS
  Build, verify and deliver a locally signed release APK (installs over earlier local builds).
.DESCRIPTION
  1. node apps/web/scripts/build.mts --release            (web app, repo root)
  2. node apps/android/tools/assets.mjs               (Android assets)
  3. gradlew :app:testDebugUnitTest :app:assembleRelease -PsantiagoLocalSigning=true -PsantiagoRevision=<short sha>
  4. aapt badging + apksigner verify + SHA-256 of the result, optional upgrade check against -ReferenceApk
  5. copy to apps\android\build\deliveries\Santiago-<versionName>[-<Label>][-dirty].apk (+ .sha256, .json)

  Never runs a clean, never overwrites a delivered APK: an identical file is reused, a different one with
  the same name gets a -2, -3 ... suffix. apps\android\build is git-ignored. Stops at the first failing step
  (non-zero exit code). With -ReferenceApk a failed upgrade check means nothing is delivered.
.PARAMETER ReferenceApk
  Earlier APK (or folder: newest *.apk) the new build must be able to update: same package, same signer,
  versionCode not lower.
.PARAMETER Label
  Optional suffix for the file name, e.g. preview3.
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File apps\android\tools\Build-LocalApk.ps1 -Label preview3 -ReferenceApk apps\android\build\checkpoints
#>
[CmdletBinding()]
param(
    [string]$ReferenceApk,
    [ValidatePattern('^[A-Za-z0-9._-]{1,40}$')][string]$Label,
    [string]$OutputDir,
    [switch]$SkipTests,
    [switch]$SkipWebAssets,
    [string[]]$GradleArgs = @(),
    [string]$ExpectedPackage = 'app.omniroute.santiago',
    [string]$SdkRoot,
    [string]$BuildToolsVersion,
    [string]$JavaHome,
    [switch]$PassThru
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ApkTools.ps1')

function Write-Step {
    param([string]$Text)
    $script:stepNo++
    Write-Host ''
    Write-Host ("==> [{0}/{1}] {2}  (+{3:mm\:ss})" -f $script:stepNo, $script:stepTotal, $Text, $script:clock.Elapsed)
}

function Write-NewFile {
    # Create a text file; never overwrite. Returns $false if it already exists.
    param([string]$Path, [string]$Text)
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write)
    }
    catch [System.IO.IOException] {
        if (Test-Path -LiteralPath $Path) { return $false }
        throw
    }
    try {
        $bytes = (New-Object System.Text.UTF8Encoding $false).GetBytes($Text)
        $fs.Write($bytes, 0, $bytes.Length)
    }
    finally { $fs.Dispose() }
    return $true
}

function Publish-Delivery {
    # Copy $Source into $Dir as $BaseName.apk without ever replacing an existing, different file.
    param([string]$Source, [string]$Dir, [string]$BaseName, [string]$Sha256)
    [void](New-Item -ItemType Directory -Force -Path $Dir)
    $size = (Get-Item -LiteralPath $Source).Length
    foreach ($f in (Get-ChildItem -LiteralPath $Dir -Filter '*.apk' -File)) {
        if ($f.Length -eq $size -and (Get-Sha256 $f.FullName) -eq $Sha256) {
            return [pscustomobject]@{ Path = $f.FullName; Reused = $true }
        }
    }
    $tmp = Join-Path $Dir ('.partial-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [System.IO.File]::Copy($Source, $tmp, $false)
        if ((Get-Sha256 $tmp) -ne $Sha256) { throw 'Copy of the APK does not match its SHA-256.' }
        for ($i = 1; $i -le 999; $i++) {
            $name = if ($i -eq 1) { "$BaseName.apk" } else { "$BaseName-$i.apk" }
            $dest = Join-Path $Dir $name
            if (Test-Path -LiteralPath $dest) { continue }
            try {
                [System.IO.File]::Move($tmp, $dest)   # fails if $dest appeared in the meantime
                return [pscustomobject]@{ Path = $dest; Reused = $false }
            }
            catch [System.IO.IOException] {
                if (Test-Path -LiteralPath $dest) { continue }
                throw
            }
        }
        throw "No free file name for $BaseName in $Dir"
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }   # our own temp copy
    }
}

$script:clock = [System.Diagnostics.Stopwatch]::StartNew()
$script:stepNo = 0
$script:stepTotal = $(if ($SkipWebAssets) { 3 } else { 5 })
$savedEnv = @{}
try {
    $repo = $script:RepoRoot
    $androidDir = $script:AndroidDir
    $gradlew = Join-Path $androidDir 'gradlew.bat'
    foreach ($need in @((Join-Path $repo 'apps\web\scripts\build.mts'), (Join-Path $androidDir 'tools\assets.mjs'), $gradlew)) {
        if (-not (Test-Path -LiteralPath $need)) { throw "Not a Santiago checkout, missing: $need" }
    }
    foreach ($nm in @((Join-Path $repo 'node_modules'), (Join-Path $androidDir 'node_modules'))) {
        if (-not (Test-Path -LiteralPath $nm)) { throw "Missing $nm - run 'npm ci' there first." }
    }
    if (-not $OutputDir) { $OutputDir = Join-Path $androidDir 'build\deliveries' }
    if (-not [System.IO.Path]::IsPathRooted($OutputDir)) { $OutputDir = Join-Path (Get-Location).ProviderPath $OutputDir }

    $git = Find-Exe 'git.exe'
    $node = Find-Exe 'node.exe'
    $sdk = Find-AndroidSdk -Requested $SdkRoot
    $bt = Get-BuildTools -SdkRoot $sdk -Version $BuildToolsVersion
    $java = Find-JavaHome -Requested $JavaHome
    $sha = (Invoke-Capture -FilePath $git -Arguments @('-C', $repo, 'rev-parse', '--short', 'HEAD')).StdOut.Trim()
    if ($sha -notmatch '^[0-9a-f]{7,40}$') { throw 'Could not read the git revision.' }
    $dirty = ((Invoke-Capture -FilePath $git -Arguments @('-C', $repo, 'status', '--porcelain')).StdOut.Trim().Length -gt 0)
    $ignored = (Invoke-Capture -FilePath $git -Arguments @('-C', $repo, 'check-ignore', '-q', (Join-Path $OutputDir 'x.apk'))).ExitCode -eq 0
    Write-Host ("revision {0}{1}, JDK {2} ({3}), build-tools {4}" -f $sha, $(if ($dirty) { ' (working tree has uncommitted changes)' } else { '' }), $java.Major, $java.Home, $bt.Name)
    if (-not $ignored -and $OutputDir.StartsWith($repo, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Host "warning  $OutputDir is not git-ignored; do not commit APKs"
    }

    # Resolve the reference up front so a typo fails before the long build.
    $ref = $null
    if ($ReferenceApk) {
        $refPath = Resolve-ApkPath $ReferenceApk
        $ref = Get-ApkInfo -Apk $refPath -BuildTools $bt -JavaExe $java.Exe
        Write-Host ("reference {0}: versionCode {1}, signer {2}" -f $ref.Name, $ref.VersionCode, $ref.SignerSha256[0].Substring(0, 16))
    }

    if ($SkipWebAssets) {
        if (-not (Test-Path -LiteralPath (Join-Path $androidDir 'app\build\santiagoAssets\public\index.html'))) {
            throw '-SkipWebAssets needs existing assets in apps\android\app\build\santiagoAssets; run without it first.'
        }
        Write-Host 'Skipping web build and asset packaging (-SkipWebAssets).'
    }
    else {
        Write-Step 'Web app: node apps/web/scripts/build.mts --release'
        Invoke-Native -FilePath $node -Arguments @('apps/web/scripts/build.mts', '--release') -WorkingDirectory $repo
        Write-Step 'Android assets: node apps/android/tools/assets.mjs'
        Invoke-Native -FilePath $node -Arguments @('apps/android/tools/assets.mjs') -WorkingDirectory $repo
    }

    Write-Step 'Gradle: unit tests and signed release APK'
    $savedEnv['JAVA_HOME'] = $env:JAVA_HOME
    $savedEnv['ANDROID_HOME'] = $env:ANDROID_HOME
    $env:JAVA_HOME = $java.Home
    $env:ANDROID_HOME = $sdk
    $tasks = @()
    if (-not $SkipTests) { $tasks += ':app:testDebugUnitTest' }
    $tasks += ':app:assembleRelease'
    $gArgs = @('--console=plain') + $tasks + @('-PsantiagoLocalSigning=true', "-PsantiagoRevision=$sha") + $GradleArgs
    Invoke-Native -FilePath $gradlew -Arguments $gArgs -WorkingDirectory $androidDir

    Write-Step 'Verify: aapt badging, apksigner, SHA-256'
    $releaseDir = Join-Path $androidDir 'app\build\outputs\apk\release'
    $metaPath = Join-Path $releaseDir 'output-metadata.json'
    if (-not (Test-Path -LiteralPath $metaPath)) { throw "Gradle left no $metaPath" }
    $meta = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
    $elements = @($meta.elements)
    if ($elements.Count -ne 1) { throw "Expected one release APK, output-metadata lists $($elements.Count)." }
    $built = Join-Path $releaseDir $elements[0].outputFile
    if (-not (Test-Path -LiteralPath $built)) { throw "Missing built APK: $built" }
    $info = Get-ApkInfo -Apk $built -BuildTools $bt -JavaExe $java.Exe
    Write-ApkInfo -Info $info -Title 'Built'
    if ($info.Package -ne $ExpectedPackage) { throw "Package is '$($info.Package)', expected '$ExpectedPackage'." }
    if (-not $info.VersionName.EndsWith("-$sha")) { throw "versionName '$($info.VersionName)' does not end in -$sha (stale or wrong APK?)." }
    if ([int64]$elements[0].versionCode -ne $info.VersionCode) { throw 'output-metadata versionCode does not match the APK.' }
    if ($info.Debuggable) { throw 'The release APK is debuggable.' }
    foreach ($w in @($info.Warnings)) { Write-Host "warning  $w" }

    $cmp = $null
    if ($ref) {
        Write-Host ''
        $cmp = Compare-ApkUpgrade -New $info -Reference $ref
        Write-UpgradeResult -Result $cmp -Reference $ref
        if (-not $cmp.Ok) { throw "Upgrade check failed; nothing delivered. The build is still at $built (the next Gradle build replaces it)." }
    }

    Write-Step 'Deliver'
    $base = 'Santiago-' + ($info.VersionName -replace '[^A-Za-z0-9._+-]', '_')
    if ($Label) { $base += "-$Label" }
    if ($dirty) { $base += '-dirty' }
    $pub = Publish-Delivery -Source $built -Dir $OutputDir -BaseName $base -Sha256 $info.Sha256
    $name = Split-Path -Leaf $pub.Path
    [void](Write-NewFile -Path ($pub.Path + '.sha256') -Text ("{0} *{1}`n" -f $info.Sha256, $name))
    $manifest = [ordered]@{
        file        = $name
        sha256      = $info.Sha256
        sizeBytes   = $info.SizeBytes
        package     = $info.Package
        versionCode = $info.VersionCode
        versionName = $info.VersionName
        minSdk      = $info.MinSdk
        targetSdk   = $info.TargetSdk
        signerSha256 = @($info.SignerSha256)
        gitRevision = $sha
        dirtyTree   = $dirty
        builtAtUtc  = [DateTime]::UtcNow.ToString('o')
        unitTests   = $(if ($SkipTests) { 'skipped' } else { 'passed' })
        reference   = $(if ($ref) { [ordered]@{ file = $ref.Name; sha256 = $ref.Sha256; versionCode = $ref.VersionCode; upgradeOk = $cmp.Ok } } else { $null })
    }
    [void](Write-NewFile -Path ($pub.Path + '.json') -Text (($manifest | ConvertTo-Json -Depth 5) + "`n"))
    if ($pub.Reused) { Write-Host "An identical APK was already delivered, left untouched." }
    Write-Host ''
    Write-Host ("DONE in {0:mm\:ss}" -f $script:clock.Elapsed)
    Write-Host ("APK    {0}" -f $pub.Path)
    Write-Host ("SHA256 {0}" -f $info.Sha256)
    if ($PassThru) { [pscustomobject]@{ Path = $pub.Path; Reused = $pub.Reused; Info = $info; Upgrade = $cmp } }
    exit 0
}
catch {
    Write-Host ''
    Write-Host ('ERROR: ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
finally {
    foreach ($k in @($savedEnv.Keys)) {
        if ($null -eq $savedEnv[$k]) { Remove-Item -LiteralPath ('Env:' + $k) -ErrorAction SilentlyContinue }
        else { Set-Item -LiteralPath ('Env:' + $k) -Value $savedEnv[$k] }
    }
}
