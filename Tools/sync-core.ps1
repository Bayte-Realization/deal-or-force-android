# Deal or Force Android Thin-Shell — Core Sync, Staging & First-Boot Pack Builder
#
# Resolves $(DoFCoreDir) (either ./core git submodule or sibling ../deal-or-force-godot-4-8),
# mirrors gitignored Scripts/, core Scenes/*.tscn, and Godot res:// game/{gfx,fonts,shaders,sound},
# and builds android_game_fs.zip (+ android_game_fs.version) for fast first-boot extraction
# into OS.GetUserDataDir()/game on Android!
#
# Compatible with both Windows PowerShell 5.1 and pwsh 7+.

param(
    [string]$CoreDir = $env:DOF_CORE_DIR,
    [string]$InitSubmoduleUrl,
    [switch]$UpdateSubmodule,
    [switch]$VerifyOnly,
    [switch]$ExcludeMusic,
    [switch]$ForceRepackZip
)

$ErrorActionPreference = 'Stop'
$shellRoot = Split-Path -Parent $PSScriptRoot

if ($InitSubmoduleUrl) {
    $corePath = Join-Path $shellRoot 'core'
    if (Test-Path -LiteralPath $corePath) {
        throw "Path '$corePath' already exists; remove or update it instead of re-initializing."
    }
    Write-Host "== Adding git submodule 'core' from $InitSubmoduleUrl ==" -ForegroundColor Cyan
    Push-Location $shellRoot
    try {
        & git submodule add $InitSubmoduleUrl core
        if ($LASTEXITCODE -ne 0) { throw "git submodule add failed (exit $LASTEXITCODE)." }
    } finally {
        Pop-Location
    }
}

if ($UpdateSubmodule) {
    Write-Host '== Updating git submodule core ==' -ForegroundColor Cyan
    Push-Location $shellRoot
    try {
        & git submodule update --init --recursive
        if ($LASTEXITCODE -ne 0) { throw "git submodule update failed (exit $LASTEXITCODE)." }
    } finally {
        Pop-Location
    }
}

# Resolve core directory matching DealOrForceAndroid.csproj priority
$resolvedCore = $null
if ($CoreDir) {
    $resolvedCore = [IO.Path]::GetFullPath($CoreDir)
} elseif (Test-Path -LiteralPath (Join-Path $shellRoot 'core\Scripts\Simulation\SimulationCore.cs')) {
    $resolvedCore = Join-Path $shellRoot 'core'
} else {
    $resolvedCore = [IO.Path]::GetFullPath((Join-Path $shellRoot '..\deal-or-force-godot-4-8'))
}

$required = @(
    'GameVersion.props',
    'Scenes\MainMenu.tscn',
    'Scenes\Main.tscn',
    'Scripts\DealOrForceGame.cs',
    'Scripts\MainMenuScene.cs',
    'Scripts\GamePaths.cs',
    'Scripts\Simulation\SimulationCore.cs',
    'Scripts\Simulation\StructuredData.Dependencies.props',
    'Scripts\Rules\DealOrForce.Rules.fsproj',
    'Scripts\Platform\PlatformProfile.cs',
    'Scripts\Platform\TouchTapMode.cs',
    'Scripts\Platform\TouchGestureMath.cs',
    'Scripts\Platform\MobileTextAdapter.cs',
    'Scripts\Platform\GodotPlatformBridge.cs',
    'Scripts\Input\TouchCameraAdapter.cs',
    'game\map_data\definition.csv'
)

Write-Host ''
Write-Host '=== Deal or Force Android: Core Link & Staging ===' -ForegroundColor Cyan
Write-Host "Shell root : $shellRoot" -ForegroundColor DarkGray
Write-Host "DoFCoreDir : $resolvedCore" -ForegroundColor DarkGray

$missing = @()
foreach ($rel in $required) {
    $full = Join-Path $resolvedCore $rel
    if (-not (Test-Path -LiteralPath $full)) {
        Write-Host ("  [MISS] $rel") -ForegroundColor Red
        $missing += $rel
    }
}
if ($missing.Count -gt 0) {
    throw "Core verification failed ($($missing.Count) missing files under $resolvedCore)."
}

$coreCommit = 'local'
if (Test-Path -LiteralPath (Join-Path $resolvedCore '.git')) {
    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $coreCommit = (& git -C $resolvedCore rev-parse --short HEAD 2>&1 | Select-Object -Last 1).ToString().Trim()
    } finally {
        $ErrorActionPreference = $prevErr
    }
}
$gameVersion = ([xml](Get-Content -LiteralPath (Join-Path $resolvedCore 'GameVersion.props') -Raw)).Project.PropertyGroup.Version
Write-Host "Core HEAD  : $coreCommit (v$gameVersion)" -ForegroundColor Cyan

if ($VerifyOnly) {
    Write-Host 'Core link verified cleanly (-VerifyOnly).' -ForegroundColor Green
    exit 0
}

function Sync-Mirror([string]$Source, [string]$Dest, [string[]]$ExcludeDirs = @(), [string[]]$ExcludeFiles = @()) {
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    $rcArgs = @($Source, $Dest, '/MIR', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:2', '/W:1')
    if ($ExcludeDirs.Count -gt 0) { $rcArgs += '/XD'; $rcArgs += $ExcludeDirs }
    if ($ExcludeFiles.Count -gt 0) { $rcArgs += '/XF'; $rcArgs += $ExcludeFiles }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & robocopy @rcArgs | Out-Null
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prev
    }
    if ($code -ge 8) { throw "robocopy failed syncing $Source -> $Dest (exit $code)" }
}

# 1. Sync core Scripts/ (gitignored) so res://Scripts/*.cs and C# globs match 1:1
Write-Host '== 1/4 syncing Scripts/ (gitignored) ==' -ForegroundColor Cyan
Sync-Mirror (Join-Path $resolvedCore 'Scripts') (Join-Path $shellRoot 'Scripts') -ExcludeDirs @('Rules', 'bin', 'obj', 'tmp', 'tmp_logs') -ExcludeFiles @('*.bak', '*.tmp')

# 2. Sync core Scenes/*.tscn (gitignored; preserve AndroidBoot.tscn & AndroidShell.tscn)
Write-Host '== 2/4 syncing core Scenes/*.tscn (gitignored) ==' -ForegroundColor Cyan
foreach ($scene in @('MainMenu.tscn', 'Main.tscn', 'ScenarioMapEditor.tscn')) {
    $srcScene = Join-Path (Join-Path $resolvedCore 'Scenes') $scene
    if (Test-Path -LiteralPath $srcScene) {
        Copy-Item -LiteralPath $srcScene -Destination (Join-Path (Join-Path $shellRoot 'Scenes') $scene) -Force
    }
}

# 3. Sync Godot res:// asset folders under game/ (gfx, fonts, shaders, sound, and music by default!)
Write-Host '== 3/4 syncing res:// game assets (gfx, fonts, shaders, sound, music) ==' -ForegroundColor Cyan
$resSubfolders = @('gfx', 'fonts', 'shaders', 'sound')
if (-not $ExcludeMusic) { $resSubfolders += 'music' }
foreach ($sub in $resSubfolders) {
    $srcSub = Join-Path (Join-Path $resolvedCore 'game') $sub
    if (Test-Path -LiteralPath $srcSub) {
        Sync-Mirror $srcSub (Join-Path (Join-Path $shellRoot 'game') $sub) -ExcludeFiles @('*.import', '*.bak', '*.tmp')
    }
}

# 4. Pack android_game_fs.zip (+ android_game_fs.version) for first-boot System.IO extraction
Write-Host '== 4/4 building res://android_game_fs.zip for Android first-boot unpack ==' -ForegroundColor Cyan
$zipPath = Join-Path $shellRoot 'android_game_fs.zip'
$verPath = Join-Path $shellRoot 'android_game_fs.version'
$coreGameDir = Join-Path $resolvedCore 'game'

$excludedTopDirs = @('extensions')
if ($ExcludeMusic) { $excludedTopDirs += 'music' }

# Gather files deterministically (audio recordings .ogg/.mp3/.wav ship natively imported in Godot .pck
# so AudioAssets.Load loads them via GD.Load without duplicating 100 MB in android_game_fs.zip,
# while all sound/*.json and music/*.json declarations ARE unpacked for SoundCatalog & MusicCatalog!).
$packFiles = New-Object System.Collections.Generic.List[IO.FileInfo]
foreach ($dir in Get-ChildItem -LiteralPath $coreGameDir -Directory) {
    if ($excludedTopDirs -contains $dir.Name) { continue }
    $isAudioDir = $dir.Name -in @('sound', 'music')
    foreach ($f in Get-ChildItem -LiteralPath $dir.FullName -Recurse -File) {
        if ($f.Extension -in @('.import', '.bak', '.tmp', '.dll', '.exe', '.pdb')) { continue }
        if ($isAudioDir -and ($f.Extension.ToLowerInvariant() -in @('.ogg', '.mp3', '.wav'))) { continue }
        $packFiles.Add($f)
    }
}
foreach ($f in Get-ChildItem -LiteralPath $coreGameDir -File) {
    if ($f.Extension -in @('.import', '.bak', '.tmp', '.dll', '.exe', '.pdb')) { continue }
    $packFiles.Add($f)
}

$totalBytes = ($packFiles | Measure-Object -Property Length -Sum).Sum
$prebakedCache = Join-Path $shellRoot 'cache\map_boot_v1.bin'
$hasPrebaked = Test-Path -LiteralPath $prebakedCache
$cacheBytes = if ($hasPrebaked) { (Get-Item -LiteralPath $prebakedCache).Length } else { 0 }
$stamp = "$gameVersion-$coreCommit-$($packFiles.Count)-$totalBytes-v5-cache$cacheBytes-music$([int](-not $ExcludeMusic))"
$existingStamp = if (Test-Path -LiteralPath $verPath) { (Get-Content -LiteralPath $verPath -Raw).Trim() } else { '' }

if (-not $ForceRepackZip -and (Test-Path -LiteralPath $zipPath) -and ($existingStamp -eq $stamp)) {
    $zipMb = [math]::Round((Get-Item -LiteralPath $zipPath).Length / 1MB, 1)
    Write-Host "  android_game_fs.zip up-to-date ($zipMb MB, $($packFiles.Count) files, prebakedCache=$cacheBytes B, stamp=$stamp)" -ForegroundColor Green
} else {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $tmpZip = $zipPath + '.tmp'
    if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force }
    $archive = [System.IO.Compression.ZipFile]::Open($tmpZip, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        $baseLen = $coreGameDir.Length + 1
        foreach ($f in $packFiles) {
            $entryName = $f.FullName.Substring($baseLen).Replace('\', '/')
            # STORE already-compressed media without wasting CPU on Android first-boot unpack;
            # quickly deflate text/JSON/CSV/YAML/shaders.
            $level = if ($f.Extension.ToLowerInvariant() -in @('.png', '.jpg', '.jpeg', '.webp', '.ogg', '.mp3', '.zip', '.gz', '.woff2')) {
                [System.IO.Compression.CompressionLevel]::NoCompression
            } else {
                [System.IO.Compression.CompressionLevel]::Fastest
            }
            $null = [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $f.FullName, $entryName, $level)
        }
        if ($hasPrebaked) {
            $null = [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $archive, $prebakedCache, 'cache/map_boot_v1.bin', [System.IO.Compression.CompressionLevel]::Fastest)
        }
    } finally {
        $archive.Dispose()
    }
    Move-Item -LiteralPath $tmpZip -Destination $zipPath -Force
    [IO.File]::WriteAllText($verPath, $stamp + "`n", [Text.UTF8Encoding]::new($false))
    $zipMb = [math]::Round((Get-Item -LiteralPath $zipPath).Length / 1MB, 1)
    Write-Host "  packed android_game_fs.zip ($zipMb MB, $($packFiles.Count) files, stamp=$stamp)" -ForegroundColor Green
}

Write-Host 'Core sync complete.' -ForegroundColor Green
exit 0
