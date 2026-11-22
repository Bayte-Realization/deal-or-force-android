# Deal or Force Android Thin-Shell — Playable APK / AAB Export & ADB Install Script
#
# Pins 64-bit .NET SDK + JDK 17 ahead of PATH, runs sync-core.ps1 (staging Scripts/, Scenes/,
# res:// assets, and android_game_fs.zip), builds DealOrForceAndroid.csproj, imports assets
# with Godot 4.8.beta3 headless, exports signed Debug APK or Release AAB, and optionally
# installs/launches via adb.
#
# Compatible with both Windows PowerShell 5.1 and pwsh 7+.

param(
    [string]$Godot = $env:GODOT_EXECUTABLE,
    [string]$CoreDir = $env:DOF_CORE_DIR,
    [switch]$Release,
    [switch]$UseDebugTemplate,
    [switch]$Install,
    [switch]$Launch,
    [string]$DeviceSerial,
    [switch]$SkipSync,
    [switch]$ExcludeMusic,
    [switch]$PrebakeMapCache,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$shellRoot = Split-Path -Parent $PSScriptRoot

# 1. Pin 64-bit .NET SDK + JDK 17
$dotnet64Dir = 'C:\Program Files\dotnet'
if (Test-Path -LiteralPath (Join-Path $dotnet64Dir 'dotnet.exe')) {
    $env:PATH = "$dotnet64Dir;$env:PATH"
}

$jdk17Home = $null
$jdkCandidates = @()
if ($env:JAVA_HOME) { $jdkCandidates += $env:JAVA_HOME }
foreach ($base in @('C:\Program Files\Microsoft', 'C:\Program Files\Eclipse Adoptium', 'C:\Program Files\Java')) {
    if (Test-Path -LiteralPath $base) {
        Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match 'jdk-?17' } |
            ForEach-Object { $jdkCandidates += $_.FullName }
    }
}
foreach ($cand in ($jdkCandidates | Select-Object -Unique)) {
    $javaExe = Join-Path $cand 'bin\java.exe'
    if (Test-Path -LiteralPath $javaExe) {
        $prevErr = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $verOut = (& $javaExe -version 2>&1) -join "`n"
        } finally {
            $ErrorActionPreference = $prevErr
        }
        if ($verOut -match 'version\s+"17\.') {
            $jdk17Home = $cand
            break
        }
    }
}
if ($jdk17Home) {
    $env:JAVA_HOME = $jdk17Home
    $env:PATH = "$(Join-Path $jdk17Home 'bin');$env:PATH"
}

$androidSdk = $null
foreach ($cand in @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, (Join-Path $env:LOCALAPPDATA 'Android\Sdk'), 'C:\Android\Sdk')) {
    if ($cand -and (Test-Path -LiteralPath $cand)) {
        $androidSdk = $cand
        break
    }
}
if ($androidSdk) {
    $env:ANDROID_HOME = $androidSdk
    $env:ANDROID_SDK_ROOT = $androidSdk
    $pt = Join-Path $androidSdk 'platform-tools'
    if (Test-Path -LiteralPath $pt) { $env:PATH = "$pt;$env:PATH" }
}

# 2. Sync shared core + pack android_game_fs.zip
$syncArgs = @{}
if ($CoreDir) { $syncArgs['CoreDir'] = $CoreDir }
if ($DryRun) { $syncArgs['VerifyOnly'] = $true }
if ($ExcludeMusic) { $syncArgs['ExcludeMusic'] = $true }
if ($PrebakeMapCache) { $syncArgs['PrebakeMapCache'] = $true }
if (-not $SkipSync) {
    & (Join-Path $PSScriptRoot 'sync-core.ps1') @syncArgs
    if ($LASTEXITCODE -ne 0) { throw 'Core sync failed.' }
}

$preset = if ($Release) { 'Android (Release AAB)' } else { 'Android (Debug APK)' }
$outRel = if ($Release) { 'build\android\DealOrForce-release.aab' } elseif ($UseDebugTemplate) { 'build\android\DealOrForce-debug.apk' } else { 'build\android\DealOrForce-release.apk' }
$artifactPath = Join-Path $shellRoot $outRel
$templateDir = Join-Path $env:APPDATA 'Godot\export_templates\4.8.beta3.mono'
$useReleaseExport = $Release -or (-not $UseDebugTemplate)
$buildConfig = if ($useReleaseExport) { 'Release' } else { 'Debug' }

# For fast release-template sideload APK (strips Godot C++ DEBUG_ENABLED assertions while keeping
# identical signing cert to existing debug-signed device installs), wire local debug keystore via env vars
# if caller did not supply custom release keystore env vars. Never hardcode credentials in export_presets.cfg!
if ($useReleaseExport -and (-not $Release) -and (-not $env:GODOT_ANDROID_KEYSTORE_RELEASE_PATH)) {
    foreach ($ksCand in @(
        (Join-Path $env:APPDATA 'Godot\keystores\debug.keystore'),
        (Join-Path $env:USERPROFILE '.android\debug.keystore')
    )) {
        if (Test-Path -LiteralPath $ksCand -PathType Leaf) {
            $env:GODOT_ANDROID_KEYSTORE_RELEASE_PATH = $ksCand
            if (-not $env:GODOT_ANDROID_KEYSTORE_RELEASE_USER) { $env:GODOT_ANDROID_KEYSTORE_RELEASE_USER = 'androiddebugkey' }
            if (-not $env:GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD) { $env:GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD = 'android' }
            break
        }
    }
}

Write-Host ''
Write-Host '=== Deal or Force Android Playable Build ===' -ForegroundColor Cyan
Write-Host "  Preset   : $preset (mode=$(if ($useReleaseExport) { '--export-release' } else { '--export-debug' }), config=$buildConfig)" -ForegroundColor DarkGray
Write-Host "  Output   : $artifactPath" -ForegroundColor DarkGray
Write-Host "  JDK 17   : $(if ($jdk17Home) { $jdk17Home } else { 'MISSING' })" -ForegroundColor DarkGray
Write-Host "  SDK      : $(if ($androidSdk) { $androidSdk } else { 'MISSING' })" -ForegroundColor DarkGray
Write-Host "  Templates: $(if (Test-Path -LiteralPath (Join-Path $templateDir 'android_release.apk')) { $templateDir } else { 'MISSING' })" -ForegroundColor DarkGray
if ($env:GODOT_ANDROID_KEYSTORE_RELEASE_PATH) {
    Write-Host "  Keystore : $($env:GODOT_ANDROID_KEYSTORE_RELEASE_PATH) (alias=$($env:GODOT_ANDROID_KEYSTORE_RELEASE_USER))" -ForegroundColor DarkGray
}

if ($DryRun) {
    Write-Host '[DryRun] Environment and core verified; skipping dotnet/Godot export.' -ForegroundColor Green
    exit 0
}

if (-not $jdk17Home) { throw 'JDK 17 is required for Android exports (winget install Microsoft.OpenJDK.17).' }
if (-not $androidSdk) { throw 'Android SDK not found (install SDK Platform 36 + Build-Tools 36.1.0 + platform-tools and set ANDROID_HOME).' }
$reqTemplate = if ($useReleaseExport) { 'android_release.apk' } else { 'android_debug.apk' }
if (-not (Test-Path -LiteralPath (Join-Path $templateDir $reqTemplate))) {
    throw "Godot 4.8.beta3.mono Android export template '$reqTemplate' missing in $templateDir."
}

if (-not $Godot -or -not (Test-Path -LiteralPath $Godot)) {
    $autoGodot = 'C:\GodotEngineNet 4.8-Beta3\Godot_v4.8-beta3_mono_win64_console.exe'
    if (Test-Path -LiteralPath $autoGodot) { $Godot = $autoGodot }
}
if (-not $Godot -or -not (Test-Path -LiteralPath $Godot)) {
    throw 'Pass -Godot <matching Godot 4.8.beta3 .NET executable> or set GODOT_EXECUTABLE.'
}
if (-not [IO.Path]::GetFileName($Godot).EndsWith('_console.exe', [StringComparison]::OrdinalIgnoreCase)) {
    $consoleGodot = $Godot.Substring(0, $Godot.Length - 4) + '_console.exe'
    if (Test-Path -LiteralPath $consoleGodot -PathType Leaf) { $Godot = $consoleGodot }
}

# 3. Restore NuGet packages (incl. M1 CommunityToolkit.HighPerformance / System.Numerics.Tensors / K4os.Compression.LZ4) and compile
$csproj = Join-Path $shellRoot 'DealOrForceAndroid.csproj'
$restoreArgs = @('restore', $csproj, '--nologo')
$buildArgs = @('build', $csproj, '-c', $buildConfig, '--no-restore', '--nologo')
if ($CoreDir) {
    $restoreArgs += "-p:DoFCoreDir=$CoreDir"
    $buildArgs += "-p:DoFCoreDir=$CoreDir"
}
Write-Host '== restoring NuGet packages for DealOrForceAndroid.csproj ==' -ForegroundColor Cyan
& dotnet @restoreArgs
if ($LASTEXITCODE -ne 0) { throw "dotnet restore failed (exit $LASTEXITCODE)." }

Write-Host "== compiling DealOrForceAndroid.csproj (-c $buildConfig) ==" -ForegroundColor Cyan
& dotnet @buildArgs
if ($LASTEXITCODE -ne 0) { throw "dotnet build failed (exit $LASTEXITCODE)." }

# 4. Import assets + export APK/AAB
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $artifactPath) | Out-Null
$mode = if ($useReleaseExport) { '--export-release' } else { '--export-debug' }
$prevPref = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    Write-Host '== importing synced res:// assets via Godot headless ==' -ForegroundColor Cyan
    & $Godot --headless --editor --path $shellRoot --import 2>&1 | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Godot asset import failed with exit code $LASTEXITCODE." }

    Write-Host "== exporting via Godot ($mode) ==" -ForegroundColor Cyan
    & $Godot --headless --path $shellRoot $mode $preset $artifactPath 2>&1 | Out-Host
    $exportExit = $LASTEXITCODE
} finally {
    $ErrorActionPreference = $prevPref
}

if ($exportExit -ne 0) { throw "Godot export failed with exit code $exportExit." }
if (-not (Test-Path -LiteralPath $artifactPath -PathType Leaf)) {
    throw "Export finished without creating $artifactPath."
}
$sizeMb = [math]::Round((Get-Item -LiteralPath $artifactPath).Length / 1MB, 1)
Write-Host "  Artifact ready: $artifactPath ($sizeMb MB)" -ForegroundColor Green

# 5. Optional ADB install & launch
if ($Install) {
    if ($Release) { throw '-Install expects Debug APK; use bundletool for Release AAB.' }
    $adb = Get-Command adb -ErrorAction SilentlyContinue
    if (-not $adb) { throw 'adb not found on PATH.' }
    $adbArgs = @()
    if ($DeviceSerial) { $adbArgs += @('-s', $DeviceSerial) }
    $adbArgs += @('install', '-r', $artifactPath)
    & $adb.Source @adbArgs
    if ($LASTEXITCODE -ne 0) { throw "adb install failed with exit code $LASTEXITCODE." }

    if ($Launch) {
        $launchArgs = @()
        if ($DeviceSerial) { $launchArgs += @('-s', $DeviceSerial) }
        $launchArgs += @('shell', 'monkey', '-p', 'com.bayterealization.dealorforce', '-c', 'android.intent.category.LAUNCHER', '1')
        & $adb.Source @launchArgs
    }
}

Write-Host 'Done.' -ForegroundColor Green
exit 0
