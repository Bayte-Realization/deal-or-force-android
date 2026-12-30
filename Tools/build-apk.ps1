# Deal or Force Android Thin-Shell — Playable APK / AAB Export & ADB Install Script
#
# Pins 64-bit .NET SDK + JDK 17 ahead of PATH, runs sync-core.ps1 (staging Scripts/, Scenes/,
# res:// assets, and android_game_fs.zip), builds DealOrForceAndroid.csproj, imports assets
# with Godot 4.8.stable headless, exports signed Debug APK or Release AAB, and optionally
# installs/launches via adb.
#
# Compatible with both Windows PowerShell 5.1 and pwsh 7+.

param(
    [string]$Godot = $env:GODOT_EXECUTABLE,
    [string]$CoreDir = $env:DOF_CORE_DIR,
    [switch]$Release,
    [switch]$Itch,
    [switch]$UseDebugTemplate,
    [switch]$Install,
    [switch]$Launch,
    [string]$DeviceSerial,
    [switch]$SkipSync,
    [switch]$SkipImport,
    [switch]$ExcludeMusic,
    [switch]$PrebakeMapCache,
    # The game runs on CoreCLR on Android (the owner's decision, 1 December 2026); -Mono keeps the engine's own runtime.
    [switch]$Mono,
    [string]$Crossgen2 = $env:DOF_CROSSGEN2,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
if ($Itch -and ($Release -or $UseDebugTemplate -or $Install -or $Launch)) {
    throw 'The itch.io preset exports an unsigned release APK for external signing. Use -Itch on its own.'
}
$shellRoot = Split-Path -Parent $PSScriptRoot
if ($CoreDir) {
    $CoreDir = (Resolve-Path -LiteralPath $CoreDir).Path
    # Godot starts its own MSBuild on import and export. It does not inherit the
    # properties passed to the restore and build commands below.
    $env:DOF_CORE_DIR = $CoreDir
}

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
# Both exports use the same Godot fragment factory. Unpack the Android project before core sync,
# so the sync can stage libdof_kernels.so. Preserve a different template for review.
if (-not $DryRun) {
    # A daemon left behind holds two gigabytes for hours.
    $env:GRADLE_OPTS = ('-Dorg.gradle.daemon=false ' + $env:GRADLE_OPTS).Trim()
    $gradleRoot = Join-Path $shellRoot 'android'
    $gradleBuild = Join-Path $gradleRoot 'build'
    $gradleStamp = Join-Path $gradleRoot '.build_version'
    $engineStamp = '4.8.stable.mono'
    $sourceZip = Join-Path $env:APPDATA "Godot\export_templates\$engineStamp\android_source.zip"
    if (-not (Test-Path -LiteralPath $sourceZip -PathType Leaf)) { throw "Android build template missing: $sourceZip" }
    $stamp = if (Test-Path -LiteralPath $gradleStamp) { (Get-Content -LiteralPath $gradleStamp -Raw).Trim() } else { '' }
    if ($stamp -ne $engineStamp -or -not (Test-Path -LiteralPath (Join-Path $gradleBuild 'build.gradle'))) {
        Write-Host "== unpacking the Android build template ($engineStamp) ==" -ForegroundColor Cyan
        if (Test-Path -LiteralPath $gradleBuild) {
            throw "A different or incomplete Gradle template exists in $gradleBuild. Preserve its changes before replacing it."
        }
        New-Item -ItemType Directory -Force -Path $gradleBuild | Out-Null
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($sourceZip, $gradleBuild)
        New-Item -ItemType File -Force -Path (Join-Path $gradleBuild '.gdignore') | Out-Null
        [IO.File]::WriteAllText($gradleStamp, "$engineStamp`n")
    }
    # Sound is streamed with seeks and the game's data is a zip already: neither may be deflated again
    # in what Google Play installs (godot#105852, the same rule ApkZipTool keeps for the APK).
    # Also enable R8 minification/shrinking/obfuscation on Release AAB with proguard-dof.pro
    # (keeps org.godotengine.**, net.dot.**/CoreCLR JNI, and Play Billing; preserves shrinkResources=false
    # so Godot assets and :assetPackInstallTime are never stripped).
    $proguardSrc = Join-Path $shellRoot 'proguard-dof.pro'
    if (-not (Test-Path -LiteralPath $proguardSrc -PathType Leaf)) { throw "Missing ProGuard/R8 rules file: $proguardSrc" }
    Copy-Item -LiteralPath $proguardSrc -Destination (Join-Path $gradleBuild 'proguard-dof.pro') -Force

    $gradleFile = Join-Path $gradleBuild 'build.gradle'
    $gradleText = [IO.File]::ReadAllText($gradleFile)
    $gradleChanged = $false
    $kept = "noCompress 'oggvorbisstr', 'mp3str', 'sample', 'ctex', 'zip', 'sparsepck', 'fontdata', 'pack'"
    if (-not $gradleText.Contains($kept)) {
        $gradleText = [regex]::Replace($gradleText, '(?m)^    androidResources \{[^}]*\}\s*?$', '').TrimEnd() + "`n"
        $anchor = "    assetPacks = [`":assetPackInstallTime`"]"
        if (-not $gradleText.Contains($anchor)) { throw "The Android build template changed: no '$anchor' in $gradleFile." }
        $rule = "    androidResources {`n        $kept`n    }`n`n"
        $gradleText = $gradleText.Replace($anchor, $rule + $anchor)
        $gradleChanged = $true
    }
    if ($gradleText.Contains('minifyEnabled shouldMinify()')) {
        $gradleText = $gradleText.Replace('minifyEnabled shouldMinify()', 'minifyEnabled true')
        $gradleChanged = $true
    } elseif (-not $gradleText.Contains('minifyEnabled true')) {
        throw "The Android build template changed: cannot enable R8 minifyEnabled in $gradleFile."
    }
    $origProguard = "proguardFiles getDefaultProguardFile('proguard-android-optimize.txt'), 'proguard-rules.pro'"
    $dofProguard = "proguardFiles getDefaultProguardFile('proguard-android-optimize.txt'), 'proguard-rules.pro', 'proguard-dof.pro'"
    if ($gradleText.Contains($origProguard) -and -not $gradleText.Contains($dofProguard)) {
        $gradleText = $gradleText.Replace($origProguard, $dofProguard)
        $gradleChanged = $true
    } elseif (-not $gradleText.Contains('proguard-dof.pro')) {
        throw "The Android build template changed: cannot wire proguard-dof.pro in $gradleFile."
    }
    & (Join-Path $PSScriptRoot 'SurfaceGate\Install-FirstSurface.ps1') -GradleBuild $gradleBuild
    if ($gradleChanged) {
        [IO.File]::WriteAllText($gradleFile, $gradleText)
    }
}

if (-not $SkipSync) {
    & (Join-Path $PSScriptRoot 'sync-core.ps1') @syncArgs
    if ($LASTEXITCODE -ne 0) { throw 'Core sync failed.' }
}

$preset = if ($Itch) { 'Android (itch.io APK)' } elseif ($Release) { 'Android (Release AAB)' } else { 'Android (Debug APK)' }
$outRel = if ($Itch) { 'build\android\DealOrForce-itch-mono.apk' }
          elseif ($Release) { 'build\android\DealOrForce-release.aab' }
          elseif ($UseDebugTemplate) { 'build\android\DealOrForce-debug.apk' }
          else { 'build\android\DealOrForce-release.apk' }
$artifactPath = Join-Path $shellRoot $outRel
$templateDir = Join-Path $env:APPDATA 'Godot\export_templates\4.8.stable.mono'
$useReleaseExport = $Release -or (-not $UseDebugTemplate)
$buildConfig = if ($useReleaseExport) { 'Release' } else { 'Debug' }

# For fast release-template sideload APK (strips Godot C++ DEBUG_ENABLED assertions while keeping
# identical signing cert to existing debug-signed device installs), wire local debug keystore via env vars
# if caller did not supply custom release keystore env vars. Never hardcode credentials in export_presets.cfg!
if ($useReleaseExport -and (-not $Release) -and (-not $Itch) -and (-not $env:GODOT_ANDROID_KEYSTORE_RELEASE_PATH)) {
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
$reqTemplate = 'android_source.zip'
if (-not (Test-Path -LiteralPath (Join-Path $templateDir $reqTemplate))) {
    throw "Godot 4.8.stable.mono Android export template '$reqTemplate' missing in $templateDir."
}

if (-not $Godot -or -not (Test-Path -LiteralPath $Godot)) {
    $autoGodot = 'C:\GodotEngineNet 4.8-stable\Godot_v4.8-stable_mono_win64.exe'
    if (Test-Path -LiteralPath $autoGodot) { $Godot = $autoGodot }
}
if (-not $Godot -or -not (Test-Path -LiteralPath $Godot)) {
    throw 'Pass -Godot <matching Godot 4.8 .NET executable> or set GODOT_EXECUTABLE.'
}
if (-not [IO.Path]::GetFileName($Godot).EndsWith('_console.exe', [StringComparison]::OrdinalIgnoreCase)) {
    $consoleGodot = $Godot.Substring(0, $Godot.Length - 4) + '_console.exe'
    if (Test-Path -LiteralPath $consoleGodot -PathType Leaf) { $Godot = $consoleGodot }
}
$androidCsproj = Join-Path $shellRoot 'DealOrForceAndroid.csproj'
$androidProjectSdk = ([xml](Get-Content -LiteralPath $androidCsproj -Raw)).Project.Sdk
if ($androidProjectSdk -match '/(?<major>\d+)\.(?<minor>\d+)\.(?<patch>\d+)(?:-(?<status>[A-Za-z]+)\.?(?<number>\d+))?') {
    $expectedPrefix = "$($Matches.major).$($Matches.minor)."
    if ($Matches.patch -ne '0') { $expectedPrefix += "$($Matches.patch)." }
    $expectedPrefix += if ($Matches.status) { "$($Matches.status.ToLowerInvariant())$($Matches.number)." } else { 'stable.' }
    $actualVer = (& $Godot --version | Select-Object -Last 1).ToString().Trim()
    if (-not $actualVer.StartsWith($expectedPrefix, [StringComparison]::Ordinal)) {
        throw "Godot $actualVer ($Godot) does not match DealOrForceAndroid.csproj SDK $androidProjectSdk (wants $expectedPrefix*)."
    }
}

# 3. Restore NuGet packages (incl. M1 CommunityToolkit.HighPerformance / System.Numerics.Tensors / K4os.Compression.LZ4) and compile
$csproj = Join-Path $shellRoot 'DealOrForceAndroid.csproj'
$restoreArgs = @('restore', $csproj, '-p:NuGetAudit=false', '--nologo')
$buildArgs = @('build', $csproj, '-c', $buildConfig, '--no-restore', '--nologo')
if ($CoreDir) {
    $restoreArgs += "-p:DoFCoreDir=$CoreDir"
    $buildArgs += "-p:DoFCoreDir=$CoreDir"
}
$tempNuGetConfig = $null
$shellNuGetConfig = Join-Path $shellRoot 'NuGet.Config'
Write-Host '== restoring NuGet packages for DealOrForceAndroid.csproj ==' -ForegroundColor Cyan
& dotnet @restoreArgs
$armRestoreArgs = $restoreArgs + @('-r', 'android-arm64', '-p:GodotTargetPlatform=android', "-p:Configuration=$buildConfig")
if ($LASTEXITCODE -eq 0) {
    & dotnet @armRestoreArgs
}
if ($LASTEXITCODE -ne 0) {
    $localPackages = if ($env:NUGET_PACKAGES) { $env:NUGET_PACKAGES } else { Join-Path $env:USERPROFILE '.nuget\packages' }
    if ((Test-Path -LiteralPath $localPackages -PathType Container) -and -not (Test-Path -LiteralPath $shellNuGetConfig)) {
        Write-Host "Online NuGet restore failed; pinning temporary local NuGet.Config to $localPackages..." -ForegroundColor Yellow
        $offlineCfg = "<?xml version=`"1.0`" encoding=`"utf-8`"?>`n<configuration>`n  <packageSources>`n    <clear />`n    <add key=`"local`" value=`"$localPackages`" />`n  </packageSources>`n</configuration>`n"
        [IO.File]::WriteAllText($shellNuGetConfig, $offlineCfg, [Text.UTF8Encoding]::new($false))
        $tempNuGetConfig = $shellNuGetConfig
        & dotnet @restoreArgs
        if ($LASTEXITCODE -eq 0) {
            & dotnet @armRestoreArgs
        }
    }
}
if ($LASTEXITCODE -ne 0) {
    if ($tempNuGetConfig -and (Test-Path -LiteralPath $tempNuGetConfig)) { Remove-Item -LiteralPath $tempNuGetConfig -Force -ErrorAction SilentlyContinue }
    throw "dotnet restore failed (exit $LASTEXITCODE)."
}

Write-Host "== compiling DealOrForceAndroid.csproj (-c $buildConfig) ==" -ForegroundColor Cyan
& dotnet @buildArgs
if ($LASTEXITCODE -ne 0) {
    if ($tempNuGetConfig -and (Test-Path -LiteralPath $tempNuGetConfig)) { Remove-Item -LiteralPath $tempNuGetConfig -Force -ErrorAction SilentlyContinue }
    throw "dotnet build failed (exit $LASTEXITCODE)."
}

# 4. Import assets + export APK/AAB
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $artifactPath) | Out-Null
$mode = if ($useReleaseExport) { '--export-release' } else { '--export-debug' }
$prevPref = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    if (-not $SkipImport) {
        Write-Host '== importing synced res:// assets via Godot headless ==' -ForegroundColor Cyan
        & $Godot --headless --editor --path $shellRoot --import --quit 2>&1 | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "Godot asset import failed with exit code $LASTEXITCODE." }
    } else {
        Write-Host '== skipping Godot asset import (-SkipImport) ==' -ForegroundColor DarkCyan
    }

    Write-Host "== exporting via Godot ($mode) ==" -ForegroundColor Cyan
    & $Godot --headless --path $shellRoot $mode $preset $artifactPath 2>&1 | Out-Host
    $exportExit = $LASTEXITCODE
} finally {
    $ErrorActionPreference = $prevPref
    if ($tempNuGetConfig -and (Test-Path -LiteralPath $tempNuGetConfig)) { Remove-Item -LiteralPath $tempNuGetConfig -Force -ErrorAction SilentlyContinue }
}

if ($exportExit -ne 0) { throw "Godot export failed with exit code $exportExit." }
if (-not (Test-Path -LiteralPath $artifactPath -PathType Leaf)) {
    throw "Export finished without creating $artifactPath."
}

# 4b. Post-export APK STORED(0) upgrade + zipalign -p 4 + apksigner re-sign (for APKs)
# Eliminates double-DEFLATE on assets/android_game_fs.zip and godot#105852 audio seek stalls on all 114 audio streams!
if (-not $Release) {
    # Godot can finish exporting native files after its managed export fails.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $apk = [IO.Compression.ZipFile]::OpenRead($artifactPath)
    try {
        $assembly = 'DealOrForceAndroid.dll'
        $publish = 'assets/.godot/mono/publish'
        $managed = @($apk.Entries | Where-Object { $_.FullName -like "$publish/*/$assembly" -and $_.Length -gt 0 })
        if ($managed.Count -eq 0) { throw "APK export is missing the managed game ($assembly)." }
        $publishedAbi = [ordered]@{ 'arm64-v8a' = 'arm64'; 'x86_64' = 'x86_64' }
        foreach ($abi in $publishedAbi.Keys) {
            if (-not $apk.GetEntry("lib/$abi/libgodot_android.so")) { continue }
            $runtime = $publishedAbi[$abi]
            $entry = $apk.GetEntry("$publish/$runtime/$assembly")
            if ($null -eq $entry -or $entry.Length -eq 0) {
                throw "APK export is missing the managed game for $abi."
            }
        }
        Write-Host "  Verified managed game in $($managed.Count) APK architecture(s)." -ForegroundColor Green
    } finally {
        $apk.Dispose()
    }

    $btDir = Join-Path $androidSdk 'build-tools\36.1.0'
    if (-not (Test-Path -LiteralPath $btDir)) {
        $btDir = (Get-ChildItem -LiteralPath (Join-Path $androidSdk 'build-tools') -Directory | Sort-Object Name -Descending | Select-Object -First 1).FullName
    }
    $zipalign = Join-Path $btDir 'zipalign.exe'
    $apksigner = Join-Path $btDir 'apksigner.bat'
    if (-not (Test-Path -LiteralPath $zipalign)) { throw "Missing zipalign.exe in $btDir" }
    if (-not $Itch) {
        if (-not (Test-Path -LiteralPath $apksigner)) { throw "Missing apksigner.bat in $btDir" }

        $ksPath = $env:GODOT_ANDROID_KEYSTORE_RELEASE_PATH
        $ksAlias = if ($env:GODOT_ANDROID_KEYSTORE_RELEASE_USER) { $env:GODOT_ANDROID_KEYSTORE_RELEASE_USER } else { 'androiddebugkey' }
        $ksPass = if ($env:GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD) { $env:GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD } else { 'android' }
        if (-not $ksPath) {
            foreach ($ksCand in @(
                (Join-Path $env:APPDATA 'Godot\keystores\debug.keystore'),
                (Join-Path $env:USERPROFILE '.android\debug.keystore')
            )) {
                if (Test-Path -LiteralPath $ksCand -PathType Leaf) { $ksPath = $ksCand; break }
            }
        }
        if (-not $ksPath) { throw 'Cannot re-sign STORED APK: no keystore found.' }

    }
    $zipToolProj = Join-Path $shellRoot 'Tools\ApkZipTool\ApkZipTool.csproj'
    $unalignedApk = $artifactPath + '.stored.unaligned.apk'
    $alignedApk = $artifactPath + '.stored.aligned.apk'
    try {
        Write-Host '== 4b/5 upgrading android_game_fs.zip, audio & native .so libs to TRUE STORED(0) ==' -ForegroundColor Cyan
        & dotnet run --project $zipToolProj -c Release -- restore-apk $artifactPath $unalignedApk
        if ($LASTEXITCODE -ne 0) { throw "ApkZipTool restore-apk failed (exit $LASTEXITCODE)." }

        $prevZipPref = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $zipHelp = (& $zipalign 2>&1 | Out-String)
        } finally {
            $ErrorActionPreference = $prevZipPref
            $global:LASTEXITCODE = 0
        }
        $alignArgs = if ($zipHelp -match '-P <pagesize_kb>') { @('-f', '-P', '16', '4') } else { @('-f', '-p', '4') }
        $verifyAlignArgs = if ($zipHelp -match '-P <pagesize_kb>') { @('-c', '-P', '16', '4') } else { @('-c', '-p', '4') }

        Write-Host "== 4c/5 zipalign ($($alignArgs -join ' ')) ==" -ForegroundColor Cyan
        & $zipalign @alignArgs $unalignedApk $alignedApk
        if ($LASTEXITCODE -ne 0) { throw "zipalign failed (exit $LASTEXITCODE)." }

        if ($Itch) {
            Copy-Item -LiteralPath $alignedApk -Destination $artifactPath -Force
        } else {
            & $apksigner sign --ks $ksPath --ks-key-alias $ksAlias --ks-pass "pass:$ksPass" --out $artifactPath $alignedApk
            if ($LASTEXITCODE -ne 0) { throw "apksigner sign failed (exit $LASTEXITCODE)." }

            & $apksigner verify --print-certs $artifactPath
            if ($LASTEXITCODE -ne 0) { throw "apksigner verify failed (exit $LASTEXITCODE)." }
        }

        & $zipalign @verifyAlignArgs $artifactPath
        if ($LASTEXITCODE -ne 0) { throw "zipalign verify failed (exit $LASTEXITCODE)." }

        & dotnet run --project $zipToolProj -c Release -- verify-stored $artifactPath
        if ($LASTEXITCODE -ne 0) { throw "ApkZipTool verify-stored failed (exit $LASTEXITCODE)." }
    } finally {
        if (Test-Path -LiteralPath $unalignedApk) { Remove-Item -LiteralPath $unalignedApk -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $alignedApk) { Remove-Item -LiteralPath $alignedApk -Force -ErrorAction SilentlyContinue }
    }
}

# 4d. CoreCLR in place of Mono: days twice as fast and loading 2.5 times faster on a Galaxy S22
# (docs/CORECLR_ANDROID_2026_11_29_RU.md of the core project). The Mono file stays beside it.
if ($useReleaseExport -and -not $Mono) {
    $core = if ($CoreDir) { $CoreDir } else { Join-Path (Split-Path -Parent $shellRoot) 'deal-or-force-godot-4-8' }
    $repack = Join-Path $core 'Tools\CoreClrAndroid\build.py'
    if (-not (Test-Path -LiteralPath $repack -PathType Leaf)) { throw "No CoreCLR repackager at $repack; -Mono builds without it." }
    $clrHome = Join-Path (Split-Path -Parent $shellRoot) 'deal-or-force-tools\coreclr-android'
    if (-not $Crossgen2) { $Crossgen2 = Join-Path $clrHome 'crossgen2\crossgen2.exe' }
    if (-not (Test-Path -LiteralPath $Crossgen2 -PathType Leaf)) { throw "crossgen2.exe not found at $Crossgen2 (NuGet microsoft.netcore.app.crossgen2.win-x64, the runtime's version)." }
    $monoPath = $artifactPath -replace '-release(\.[a-z]+)$', '-mono$1'
    $clrPath = $artifactPath -replace '-release(\.[a-z]+)$', '-coreclr-new$1'
    Write-Host '== 4d/5 CoreCLR in place of Mono ==' -ForegroundColor Cyan
    $env:DOF_JAVA_HOME = $jdk17Home
    $package = 'com.bayterealization.dealorforce'
    $options = @()
    if ($Itch) {
        $package = 'com.bayterealization.dofitchfull'
        $options = @('--external-signing')
        $clrPath = Join-Path $shellRoot 'build\android\DealOrForce-itch-unsigned.apk'
    }
    & python $repack $artifactPath $clrPath --package $package --r2r $Crossgen2 --work (Join-Path $clrHome 'work') @options 2>&1 | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "The CoreCLR step failed (exit $LASTEXITCODE)." }
    if ($Itch) {
        $monoPath = $artifactPath
        $artifactPath = $clrPath
    } else {
        Move-Item -LiteralPath $artifactPath -Destination $monoPath -Force
        Move-Item -LiteralPath $clrPath -Destination $artifactPath -Force
        Remove-Item -LiteralPath ($clrPath + '.idsig') -Force -ErrorAction SilentlyContinue
    }
    Write-Host "  CoreCLR: $artifactPath" -ForegroundColor Green
    Write-Host "  Mono   : $monoPath" -ForegroundColor DarkGray
}

$sizeMb = [math]::Round((Get-Item -LiteralPath $artifactPath).Length / 1MB, 1)
Write-Host "  Artifact ready: $artifactPath ($sizeMb MB)" -ForegroundColor Green
if ($Itch) {
    Write-Host '  Unsigned APK. Verify the package, then sign it with the original itch.io identity.' -ForegroundColor Yellow
}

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
