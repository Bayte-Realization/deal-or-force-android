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
    [switch]$ForceRepackZip,
    [switch]$PrebakeMapCache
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

# 4. Optional pre-bake of map_boot_v2.bin + hydrology_v2.bin + political_rasters_v1.bin + lakes_boot_v1.bin from compiled core assembly
$cacheDir = Join-Path $shellRoot 'cache'
$prebakedMapCache = Join-Path $cacheDir 'map_boot_v2.bin'
$prebakedHydroCache = Join-Path $cacheDir 'hydrology_v2.bin'
$prebakedPolCache = Join-Path $cacheDir 'political_rasters_v1.bin'
$prebakedLakeCache = Join-Path $cacheDir 'lakes_boot_v1.bin'

if ($PrebakeMapCache) {
    Write-Host '== 3b/4 pre-baking cache/map_boot_v2.bin + hydrology_v2.bin + political_rasters_v1.bin + lakes_boot_v1.bin ==' -ForegroundColor Cyan
    $coreBin = Join-Path $resolvedCore '.godot\mono\temp\bin\Debug'
    if (-not (Test-Path -LiteralPath (Join-Path $coreBin 'DealOrForce.dll'))) {
        throw "Cannot pre-bake v2/v1 caches: missing '$coreBin\DealOrForce.dll'. Build DealOrForce.csproj in core first."
    }
    New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
    $tmpBake = Join-Path $env:TEMP ('dof_prebake_v7_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $tmpBake | Out-Null
    try {
        $dllRefs = Get-ChildItem -LiteralPath $coreBin -Filter '*.dll' -File | ForEach-Object {
            "    <Reference Include=""$($_.FullName)"" />"
        }
        $csprojText = @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net10.0</TargetFramework>
    <ImplicitUsings>enable</ImplicitUsings>
  </PropertyGroup>
  <ItemGroup>
$($dllRefs -join "`n")
  </ItemGroup>
</Project>
"@
        [IO.File]::WriteAllText((Join-Path $tmpBake 'prebake.csproj'), $csprojText, [Text.UTF8Encoding]::new($false))
        $coreRootEsc = $resolvedCore.Replace('\', '\\')
        $cacheDirEsc = $cacheDir.Replace('\', '\\')
        $progText = @"
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Threading.Tasks;
using DealOrForce;
using DealOrForce.Simulation;

static object InvokeWithDefaults(MethodInfo m, params object[] provided)
{
    var ps = m.GetParameters();
    var args = new object[ps.Length];
    for (var i = 0; i < ps.Length; i++)
        args[i] = i < provided.Length ? provided[i] : ps[i].HasDefaultValue ? ps[i].DefaultValue : null;
    return m.Invoke(null, args);
}

var coreRoot = "$coreRootEsc";
var cacheDir = "$cacheDirEsc";
Environment.CurrentDirectory = coreRoot;
AppDomain.CurrentDomain.SetData("APP_CONTEXT_BASE_DIRECTORY", coreRoot + Path.DirectorySeparatorChar);

var sw = Stopwatch.StartNew();
MapRasterCatalog.ResetCatalog();
TerrainCatalog.ResetCatalog();
HydrologyCatalog.ResetCatalog();
_ = Campaign.CreateBootstrap(20260830);
var states = WorldMapSource.States;
var control = WorldMapSource.Control;
var w = WorldMapSource.Width;
var h = WorldMapSource.Height;
var fp = MapRasterCatalog.RegionFingerprint(states);

if (!MapRasterCatalog.TryBuildProvinceTopology(states, control, w, h, out var provinces, out var provSrc))
    throw new InvalidOperationException("TryBuildProvinceTopology failed: " + provSrc);

var hydrology = HydrologyCatalog.BuildRaster(w, h);
provinces.AttachHydrology(hydrology);

var gpType = typeof(GlobePresentation);
var asm = gpType.Assembly;
var flags = BindingFlags.Static | BindingFlags.NonPublic | BindingFlags.Public;
var tllType = asm.GetType("DealOrForce.TerritoryLabelLayout", throwOnError: true);
var rllType = asm.GetType("DealOrForce.RiverLabelLayout", throwOnError: true);
var countryAnchorsObj = InvokeWithDefaults(tllType.GetMethod("BuildTerritoryLabelAnchors", flags), control, w, h);
var regionAnchorsObj = InvokeWithDefaults(gpType.GetMethod("BuildRegionAnchorsDownsampled", flags), states, w, h);
var riverAnchorsObj = InvokeWithDefaults(rllType.GetMethod("BuildAnchors", flags), HydrologyCatalog.RiverFeatures);

var cachedCountry = (CachedLabelAnchor[])InvokeWithDefaults(gpType.GetMethod("ToCachedAnchors", flags), countryAnchorsObj);
var cachedRegion = (CachedLabelAnchor[])InvokeWithDefaults(gpType.GetMethod("ToCachedAnchors", flags), regionAnchorsObj);
var cachedRiver = (CachedRiverAnchor[])InvokeWithDefaults(gpType.GetMethod("ToCachedRiverAnchors", flags), riverAnchorsObj);

var bundle = new MapBootCacheData
{
    Provinces = provinces,
    ProvinceSource = provSrc,
    HydrologySource = hydrology.Source,
    CountryAnchors = cachedCountry,
    RegionAnchors = cachedRegion,
    RiverAnchors = cachedRiver,
    HasTerrainSurfaceSlots = false
};

if (!MapBootCache.TryWrite(cacheDir, fp, bundle, out var mapErr, includeTerrainSurfaceSlots: false))
    throw new InvalidOperationException("MapBootCache.TryWrite failed: " + mapErr);
if (!MapBootCache.TryRead(cacheDir, fp, w, h, out var restoredMap, out var mapReadErr))
    throw new InvalidOperationException("MapBootCache.TryRead verification failed: " + mapReadErr);

var lakeSdf = HydrologySurfaceData.BuildLakeSdf(hydrology);
var riverCourses = hydrology.AuthoredRivers
    ? RasterRiverCourses.Extract(hydrology)
    : HydrologyCatalog.RiverFeatures;
var riverCentre = HydrologySurfaceData.BuildCentreline(w, h, riverCourses);
var hydroData = new HydrologyBootCacheData
{
    LakeSdfR8 = lakeSdf ?? Array.Empty<byte>(),
    RiverCentreRgba8 = riverCentre ?? Array.Empty<byte>(),
    HydrologySource = hydrology.Source ?? ""
};
if (!MapBootCache.TryWriteHydrology(cacheDir, fp, w, h, hydroData, out var hydroErr))
    throw new InvalidOperationException("MapBootCache.TryWriteHydrology failed: " + hydroErr);
if (!MapBootCache.TryReadHydrology(cacheDir, fp, w, h, out var restoredHydro, out var hydroReadErr))
    throw new InvalidOperationException("MapBootCache.TryReadHydrology verification failed: " + hydroReadErr);

// 3. Pre-bake LZ4-compressed political_rasters_v1.bin matching GlobePresentation.BuildPoliticalMap 1:1 path
var politicalScaleField = gpType.GetField("PoliticalScale", flags);
var politicalScale = politicalScaleField is not null ? Convert.ToInt32(politicalScaleField.GetRawConstantValue() ?? politicalScaleField.GetValue(null)) : 3;
var politicalWidth = w / politicalScale;
var politicalHeight = h / politicalScale;
var plateProvinces = new ushort[politicalWidth * politicalHeight];
var plateHolders = new ushort[politicalWidth * politicalHeight];
var plateGeography = new byte[politicalWidth * politicalHeight];
var plateClass = new byte[politicalWidth * politicalHeight];
var regionIds = new byte[w * h * 2];
var provinceIds = new byte[w * h * 2];
var nationIds = new byte[w * h * 2];
var cellToProvince = provinces.CellToProvince;
var provinceToNation = provinces.ProvinceToNation;
var provinceToState = provinces.ProvinceToState;

Parallel.For(0, politicalHeight, band =>
{
    var yStart = band * politicalScale;
    var yEnd = Math.Min(yStart + politicalScale, h);
    var plateRow = band * politicalWidth;
    for (var y = yStart; y < yEnd; y++)
    {
        var row = y * w;
        var southRow = (y + 1 < h ? y + 1 : h - 1) * w;
        var northRow = (y > 0 ? y - 1 : 0) * w;
        var idWrite = row * 2;
        for (var x = 0; x < w; x++, idWrite += 2)
        {
            var index = row + x;
            var provinceId = cellToProvince[index];
            var controlId = provinceId > 0 ? provinceToNation[provinceId] : control[index];
            var regionId = provinceId > 0 ? provinceToState[provinceId] : states[index];
            nationIds[idWrite] = (byte)(controlId & 0xFF);
            nationIds[idWrite + 1] = (byte)((controlId >> 8) & 0xFF);
            regionIds[idWrite] = (byte)(regionId & 0xFF);
            regionIds[idWrite + 1] = (byte)((regionId >> 8) & 0xFF);
            if (provinceId > 0)
            {
                provinceIds[idWrite] = (byte)(provinceId & 0xFF);
                provinceIds[idWrite + 1] = (byte)((provinceId >> 8) & 0xFF);
            }
            if (controlId == 0) continue;

            var east = row + (x + 1 == w ? 0 : x + 1);
            var west = row + (x == 0 ? w - 1 : x - 1);
            var south = southRow + x;
            var north = northRow + x;
            var shore = control[east] == 0 || control[west] == 0 || control[south] == 0 || control[north] == 0;
            var frontier = control[east] != controlId || control[west] != controlId ||
                control[south] != controlId || control[north] != controlId;
            var regionLine = states[east] != regionId || states[west] != regionId ||
                states[south] != regionId || states[north] != regionId;
            var cell = plateRow + (x / politicalScale);
            if (shore) plateGeography[cell] |= PoliticalPlate.Coast;
            if (regionLine) plateGeography[cell] |= PoliticalPlate.RegionLine;
            var cellClass = (byte)(frontier ? 3 : regionLine ? 2 : 1);
            if (cellClass <= plateClass[cell]) continue;
            plateClass[cell] = cellClass;
            plateProvinces[cell] = provinceId;
            plateHolders[cell] = controlId;
        }
    }
});

var polData = new PoliticalRasterBootCacheData
{
    PlateProvinces = plateProvinces,
    PlateHolders = plateHolders,
    PlateGeography = plateGeography,
    PlateClass = plateClass,
    RegionIds = regionIds,
    ProvinceIds = provinceIds,
    NationIds = nationIds
};
if (!MapBootCache.TryWritePoliticalRasters(cacheDir, fp, w, h, politicalScale, polData, out var polErr))
    throw new InvalidOperationException("MapBootCache.TryWritePoliticalRasters failed: " + polErr);
if (!MapBootCache.TryReadPoliticalRasters(cacheDir, fp, w, h, politicalScale, out var restoredPol, out var polReadErr))
    throw new InvalidOperationException("MapBootCache.TryReadPoliticalRasters verification failed: " + polReadErr);

// 4. Pre-bake lakes_boot_v1.bin (eliminates cold vector hydrology lake flood-fill on Android/BlueStacks!)
if (!LakeRegions.TryWriteBootCache(cacheDir, w, h, out var lakeErr))
    throw new InvalidOperationException("LakeRegions.TryWriteBootCache failed: " + lakeErr);
var lakeFile = Path.Combine(cacheDir, LakeRegions.BootCacheFileName);
uint lakeMagic;
int lakeVer;
using (var br = new BinaryReader(File.OpenRead(lakeFile)))
{
    lakeMagic = br.ReadUInt32();
    lakeVer = br.ReadInt32();
}
if (lakeMagic != LakeRegions.BootCacheMagic || lakeVer != LakeRegions.BootCacheFormatVersion)
    throw new InvalidOperationException("lakes_boot_v1.bin header mismatch: magic=0x" + lakeMagic.ToString("X8") + " ver=" + lakeVer);

var mapBytes = new FileInfo(Path.Combine(cacheDir, MapBootCache.FileName)).Length;
var hydroBytes = new FileInfo(Path.Combine(cacheDir, MapBootCache.HydrologyFileName)).Length;
var polBytes = new FileInfo(Path.Combine(cacheDir, MapBootCache.PoliticalRasterFileName)).Length;
var lakeBytes = new FileInfo(lakeFile).Length;
Console.WriteLine("PREBAKE_M3A_OK map_boot_v2=" + mapBytes + " B hydrology_v2=" + hydroBytes +
    " B political_rasters_v1=" + polBytes + " B lakes_boot_v1=" + lakeBytes +
    " B fp=" + fp + " scale=" + politicalScale +
    " provinces=" + restoredMap.Provinces.ProvinceCount +
    " lakeR8=" + restoredHydro.LakeSdfR8.Length + " riverRgba8=" + restoredHydro.RiverCentreRgba8.Length +
    " plateCells=" + restoredPol.PlateProvinces.Length + " lakeMagic=0x" + lakeMagic.ToString("X8") +
    " ms=" + sw.ElapsedMilliseconds);
"@
        [IO.File]::WriteAllText((Join-Path $tmpBake 'Program.cs'), $progText, [Text.UTF8Encoding]::new($false))
        $dotnet64 = 'C:\Program Files\dotnet'
        if (Test-Path -LiteralPath (Join-Path $dotnet64 'dotnet.exe')) { $env:PATH = "$dotnet64;$env:PATH" }
        & dotnet run --project (Join-Path $tmpBake 'prebake.csproj') --nologo
        if ($LASTEXITCODE -ne 0) { throw "Pre-bake of map_boot_v2.bin + hydrology_v2.bin + political_rasters_v1.bin failed (exit $LASTEXITCODE)." }
    } finally {
        if (Test-Path -LiteralPath $tmpBake) { Remove-Item -LiteralPath $tmpBake -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# 5. Pack android_game_fs.zip (+ android_game_fs.version) for fast parallel first-boot extraction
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
$hasMapCache = Test-Path -LiteralPath $prebakedMapCache
$hasHydroCache = Test-Path -LiteralPath $prebakedHydroCache
$hasPolCache = Test-Path -LiteralPath $prebakedPolCache
$hasLakeCache = Test-Path -LiteralPath $prebakedLakeCache
$mapCacheBytes = if ($hasMapCache) { (Get-Item -LiteralPath $prebakedMapCache).Length } else { 0 }
$hydroCacheBytes = if ($hasHydroCache) { (Get-Item -LiteralPath $prebakedHydroCache).Length } else { 0 }
$polCacheBytes = if ($hasPolCache) { (Get-Item -LiteralPath $prebakedPolCache).Length } else { 0 }
$lakeCacheBytes = if ($hasLakeCache) { (Get-Item -LiteralPath $prebakedLakeCache).Length } else { 0 }
$stamp = "$gameVersion-$coreCommit-$($packFiles.Count)-$totalBytes-v7-mb$mapCacheBytes-hy$hydroCacheBytes-pr$polCacheBytes-lk$lakeCacheBytes-music$([int](-not $ExcludeMusic))"
$existingStamp = if (Test-Path -LiteralPath $verPath) { (Get-Content -LiteralPath $verPath -Raw).Trim() } else { '' }

if (-not $ForceRepackZip -and (Test-Path -LiteralPath $zipPath) -and ($existingStamp -eq $stamp)) {
    $zipMb = [math]::Round((Get-Item -LiteralPath $zipPath).Length / 1MB, 1)
    Write-Host "  android_game_fs.zip up-to-date ($zipMb MB, $($packFiles.Count) files, map_v2=$mapCacheBytes B, hydro_v2=$hydroCacheBytes B, pol_v1=$polCacheBytes B, lake_v1=$lakeCacheBytes B, stamp=$stamp)" -ForegroundColor Green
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
        if ($hasMapCache) {
            $null = [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $archive, $prebakedMapCache, 'cache/map_boot_v2.bin', [System.IO.Compression.CompressionLevel]::Fastest)
        }
        if ($hasHydroCache) {
            # hydrology_v2.bin is already internally Deflate-compressed by MapBootCache.TryWriteHydrology!
            $null = [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $archive, $prebakedHydroCache, 'cache/hydrology_v2.bin', [System.IO.Compression.CompressionLevel]::NoCompression)
        }
        if ($hasPolCache) {
            # political_rasters_v1.bin is already internally LZ4-compressed by MapBootCache.TryWritePoliticalRasters!
            $null = [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $archive, $prebakedPolCache, 'cache/political_rasters_v1.bin', [System.IO.Compression.CompressionLevel]::NoCompression)
        }
        if ($hasLakeCache) {
            $null = [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $archive, $prebakedLakeCache, 'cache/lakes_boot_v1.bin', [System.IO.Compression.CompressionLevel]::Fastest)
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
