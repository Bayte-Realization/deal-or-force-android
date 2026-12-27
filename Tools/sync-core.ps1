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
    [switch]$PrebakeMapCache,
    [switch]$ExcludeTerrainLoosePngs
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
    'Scripts\MenuGlobe.cs',
    'Scripts\GameDiagnosticLogger.cs',
    'Scripts\GamePaths.cs',
    'Scripts\Simulation\SimulationCore.cs',
    'Scripts\Simulation\StructuredData.Dependencies.props',
    'Scripts\Rules\DealOrForce.Rules.fsproj',
    'Scripts\Platform\BootCrashDiagnostics.cs',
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
    & (Join-Path $PSScriptRoot 'verify-back-routing.ps1') -CoreDir $resolvedCore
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

# 3a. Sync missing .import files (preserving UID without stale PC cache paths), prune orphans,
# and enforce mobile texture size limits. Keep compress/mode=0 for CPU GetImage()-read assets
# on GLES3, while using ETC2/ASTC VRAM compression (compress/mode=2) for large pure-GPU splash,
# menu-globe, brand, and sky textures that never call GetImage() on mobile.
Write-Host '== 3a/4 applying mobile texture .import caps & selective ETC2/ASTC ==' -ForegroundColor Cyan

function Get-MobileTextureImportOverrides([string]$relAssetUnix) {
    $ov = [ordered]@{ 'compress/mode' = '0' }
    if ($relAssetUnix -match '^gfx/flags/[^/]+\.png$') {
        $ov['process/size_limit'] = '256'
        $ov['mipmaps/generate'] = 'true'
    } elseif ($relAssetUnix -match '^gfx/loading/') {
        $ov['compress/mode'] = '2'
        $ov['process/size_limit'] = '1280'
    } elseif ($relAssetUnix -eq 'gfx/interface/brand/menu_globe.jpg') {
        $ov['compress/mode'] = '2'
        $ov['process/size_limit'] = '2048'
        $ov['mipmaps/generate'] = 'true'
    } elseif ($relAssetUnix -eq 'gfx/interface/brand/menu_globe_lights.png') {
        $ov['compress/mode'] = '2'
        $ov['process/size_limit'] = '1024'
    } elseif ($relAssetUnix -eq 'gfx/interface/brand/menu_world.png') {
        $ov['compress/mode'] = '2'
        $ov['process/size_limit'] = '1280'
    } elseif ($relAssetUnix -eq 'gfx/globe/globe_space_background.png') {
        $ov['compress/mode'] = '2'
        $ov['process/size_limit'] = '2048'
        $ov['mipmaps/generate'] = 'true'
    } elseif ($relAssetUnix -match '(?:^|/)studio_logo_[^/]+\.png$') {
        # The studio mark is flat colour with sharp edges and is the first thing on screen.
        # It stays lossless (about 3.5 MB at 1024 px, with the mipmaps the core asks for);
        # the textured game plaques below take block compression without showing it.
        $ov['compress/mode'] = '0'
        $ov['process/size_limit'] = '1024'
    } elseif ($relAssetUnix -match '(?:^|/)(?:game_logo_|brand_logo_)[^/]+\.png$') {
        $ov['compress/mode'] = '2'
        $ov['process/size_limit'] = '1024'
    }
    return $ov
}

function Split-ImportSections([string]$text, [bool]$stripCachePaths) {
    $remap = New-Object System.Collections.Generic.List[string]
    $deps = New-Object System.Collections.Generic.List[string]
    $params = New-Object System.Collections.Generic.List[string]
    $section = ''
    $skipBraceBlock = $false
    foreach ($raw in ($text -split "`r?`n")) {
        $line = $raw.TrimEnd("`r")
        $trimmed = $line.Trim()
        if ($trimmed -match '^\[(.+)\]$') {
            $section = $Matches[1].ToLowerInvariant()
            $skipBraceBlock = $false
            continue
        }
        if ($skipBraceBlock) {
            if ($trimmed -eq '}') { $skipBraceBlock = $false }
            continue
        }
        switch ($section) {
            'remap' {
                if ($stripCachePaths) {
                    if ($trimmed -like 'path=*') { continue }
                    if ($trimmed -like 'metadata={*') {
                        if (-not $trimmed.EndsWith('}')) { $skipBraceBlock = $true }
                        continue
                    }
                }
                $remap.Add($line)
            }
            'deps' {
                if ($stripCachePaths -and $trimmed -like 'dest_files=*') { continue }
                $deps.Add($line)
            }
            'params' {
                $params.Add($line)
            }
        }
    }
    return [pscustomobject]@{
        Remap = $remap
        Deps = $deps
        Params = $params
    }
}

function Apply-ParamOverrides([System.Collections.Generic.List[string]]$paramLines, [System.Collections.Specialized.IOrderedDictionary]$overrides) {
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $out = New-Object System.Collections.Generic.List[string] ($paramLines.Count + $overrides.Count)
    foreach ($line in $paramLines) {
        $eq = $line.IndexOf('=')
        if ($eq -gt 0) {
            $k = $line.Substring(0, $eq).Trim()
            if ($overrides.Contains($k)) {
                [void]$seen.Add($k)
                $out.Add("$k=$($overrides[$k])")
                continue
            }
        }
        $out.Add($line)
    }
    foreach ($k in $overrides.Keys) {
        if (-not $seen.Contains($k)) {
            $out.Add("$k=$($overrides[$k])")
        }
    }
    return $out
}

function Format-ImportFile($sections) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("[remap]`n`n")
    foreach ($l in $sections.Remap) {
        if ($l.Length -gt 0) { [void]$sb.Append($l).Append("`n") }
    }
    [void]$sb.Append("`n[deps]`n`n")
    foreach ($l in $sections.Deps) {
        if ($l.Length -gt 0) { [void]$sb.Append($l).Append("`n") }
    }
    [void]$sb.Append("`n[params]`n`n")
    foreach ($l in $sections.Params) {
        if ($l.Length -gt 0) { [void]$sb.Append($l).Append("`n") }
    }
    return $sb.ToString()
}

$androidGameDir = Join-Path $shellRoot 'game'
$coreGameRoot = Join-Path $resolvedCore 'game'
$utf8NoBom = [Text.UTF8Encoding]::new($false)
$prunedImports = 0
$copiedImports = 0
$updatedImports = 0
$inspectedImports = 0

if (Test-Path -LiteralPath $androidGameDir) {
    foreach ($imp in (Get-ChildItem -LiteralPath $androidGameDir -Recurse -Filter '*.import' -File)) {
        $assetPath = $imp.FullName.Substring(0, $imp.FullName.Length - 7)
        if (-not (Test-Path -LiteralPath $assetPath)) {
            Remove-Item -LiteralPath $imp.FullName -Force
            $prunedImports++
        }
    }
}

foreach ($sub in $resSubfolders) {
    $srcSub = Join-Path $coreGameRoot $sub
    $dstSub = Join-Path $androidGameDir $sub
    if (-not (Test-Path -LiteralPath $srcSub) -or -not (Test-Path -LiteralPath $dstSub)) { continue }
    foreach ($coreImp in (Get-ChildItem -LiteralPath $srcSub -Recurse -Filter '*.import' -File)) {
        $relImp = $coreImp.FullName.Substring($coreGameRoot.Length + 1)
        $dstImp = Join-Path $androidGameDir $relImp
        $dstAsset = $dstImp.Substring(0, $dstImp.Length - 7)
        if (-not (Test-Path -LiteralPath $dstAsset)) { continue }

        $coreText = [IO.File]::ReadAllText($coreImp.FullName)
        $isNew = -not (Test-Path -LiteralPath $dstImp)
        if ($isNew) {
            $sections = Split-ImportSections $coreText $true
        } else {
            $androidText = [IO.File]::ReadAllText($dstImp)
            $androidSections = Split-ImportSections $androidText $false
            $coreSections = Split-ImportSections $coreText $false
            $sections = [pscustomobject]@{
                Remap = $androidSections.Remap
                Deps = $androidSections.Deps
                Params = if ($coreSections.Params.Count -gt 0) { $coreSections.Params } else { $androidSections.Params }
            }
        }

        $isTexture = $false
        foreach ($r in $sections.Remap) {
            if ($r.Trim() -eq 'importer="texture"') { $isTexture = $true; break }
        }
        if ($isTexture) {
            $relAssetUnix = $relImp.Substring(0, $relImp.Length - 7).Replace('\', '/').ToLowerInvariant()
            $overrides = Get-MobileTextureImportOverrides $relAssetUnix
            $sections.Params = Apply-ParamOverrides $sections.Params $overrides
        }

        $inspectedImports++
        $formatted = Format-ImportFile $sections
        if ($isNew) {
            [IO.File]::WriteAllText($dstImp, $formatted, $utf8NoBom)
            $copiedImports++
        } else {
            $existingNorm = [IO.File]::ReadAllText($dstImp).Replace("`r`n", "`n")
            if ($existingNorm -ne $formatted) {
                [IO.File]::WriteAllText($dstImp, $formatted, $utf8NoBom)
                $updatedImports++
            }
        }
    }
}
Write-Host ("  .import check: inspected={0} copied={1} updated={2} pruned={3}" -f $inspectedImports, $copiedImports, $updatedImports, $prunedImports) -ForegroundColor DarkGray

# 4. Clean stale v1 cache and optionally pre-bake all binary caches + sprite_index_v1.json
$cacheDir = Join-Path $shellRoot 'cache'
$staleV1Cache = Join-Path $cacheDir 'map_boot_v1.bin'
if (Test-Path -LiteralPath $staleV1Cache) {
    Remove-Item -LiteralPath $staleV1Cache -Force
    Write-Host '  removed stale cache/map_boot_v1.bin' -ForegroundColor DarkGray
}
$prebakedMapCache = Join-Path $cacheDir 'map_boot_v2.bin'
$prebakedHydroCache = Join-Path $cacheDir 'hydrology_v2.bin'
$prebakedPolCache = Join-Path $cacheDir 'political_rasters_v1.bin'
$prebakedLakeCache = Join-Path $cacheDir 'lakes_boot_v1.bin'
$prebakedBootRasterCache = Join-Path $cacheDir 'world_raster_boot_v1.bin'
$prebakedSpriteIndex = Join-Path $cacheDir 'sprite_index_v1.json'

if ($PrebakeMapCache) {
    Write-Host '== 3b/4 pre-baking cache/world_raster_boot_v1 + map_boot_v2 (w/ TerrainSurfaceSlots) + hydrology_v2 + political_rasters_v1 + lakes_boot_v1 + sprite_index_v1 ==' -ForegroundColor Cyan
    $coreBin = Join-Path $resolvedCore '.godot\mono\temp\bin\Debug'
    if (-not (Test-Path -LiteralPath (Join-Path $coreBin 'DealOrForce.dll'))) {
        throw "Cannot pre-bake v2/v1 caches: missing '$coreBin\DealOrForce.dll'. Build DealOrForce.csproj in core first."
    }
    New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
    $tmpBake = Join-Path $env:TEMP ('dof_prebake_v8_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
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
TerritorialTopology.ResetCatalog();

var gpType = typeof(GlobePresentation);
var asm = gpType.Assembly;
var flags = BindingFlags.Static | BindingFlags.NonPublic | BindingFlags.Public;
var w = WorldMapSource.Width;
var h = WorldMapSource.Height;
var bootRasterPath = Path.Combine(cacheDir, MapBootCache.BootRasterFileName);
var topoType = typeof(TerritorialTopology);
var prebakeArgs = new object[] { cacheDir, null };
var prebakeMethod = topoType.GetMethod("TryPrebakeBootRasters", flags)
    ?? throw new MissingMethodException("TerritorialTopology.TryPrebakeBootRasters");
if (!(bool)(prebakeMethod.Invoke(null, prebakeArgs) ?? false))
    throw new InvalidOperationException("TerritorialTopology.TryPrebakeBootRasters failed: " + prebakeArgs[1]);

var keyArgs = new object[] { w, h, 0UL, 0UL };
(topoType.GetMethod("ComputeBootRasterKeys", flags)
    ?? throw new MissingMethodException("TerritorialTopology.ComputeBootRasterKeys")).Invoke(null, keyArgs);
var contentKey = (ulong)keyArgs[2];
var sourcePngKey = (ulong)keyArgs[3];

var bootLakesArgs = new object[] { bootRasterPath, contentKey, sourcePngKey, w, h, null, 0UL, 0UL };
var bootLakesMethod = Array.Find(
    typeof(MapBootCache).GetMethods(flags),
    m => m.Name == "TryReadBootLakesFile" && m.GetParameters().Length == 8)
    ?? throw new MissingMethodException("MapBootCache.TryReadBootLakesFile(8)");
if (!(bool)(bootLakesMethod.Invoke(null, bootLakesArgs) ?? false))
    throw new InvalidOperationException("world_raster_boot_v1.bin header/lake verification failed!");
var bootFp = (ulong)bootLakesArgs[6];

var layerMethod = typeof(MapBootCache).GetMethod("TryReadBootRasterLayerFile", flags)
    ?? throw new MissingMethodException("MapBootCache.TryReadBootRasterLayerFile");
var statesLayerArgs = new object[] { bootRasterPath, contentKey, sourcePngKey, w, h, false, null, null };
if (!(bool)(layerMethod.Invoke(null, statesLayerArgs) ?? false))
    throw new InvalidOperationException("world_raster_boot_v1.bin states layer verification failed!");
var controlLayerArgs = new object[] { bootRasterPath, contentKey, sourcePngKey, w, h, true, null, null };
if (!(bool)(layerMethod.Invoke(null, controlLayerArgs) ?? false))
    throw new InvalidOperationException("world_raster_boot_v1.bin control layer verification failed!");

var states = (ushort[])statesLayerArgs[6];
var control = (ushort[])controlLayerArgs[6];
var fp = MapRasterCatalog.RegionFingerprint(states);
if (fp != bootFp)
    throw new InvalidOperationException("world_raster_boot_v1.bin fingerprint mismatch: " + bootFp + " != " + fp);
_ = Campaign.CreateBootstrap(20260830);

if (!MapRasterCatalog.TryBuildProvinceTopology(states, control, w, h, out var provinces, out var provSrc))
    throw new InvalidOperationException("TryBuildProvinceTopology failed: " + provSrc);

// Ensure TerrainSurfaceSlots (5760x2880) are populated before baking map_boot_v2.bin so Android skips
// decoding 5760x2880 terrain.png on every launch (saves 2-4 s on phone/BlueStacks!).
if (provinces.TerrainSurfaceSlots is null || provinces.TerrainSurfaceSlots.Length != w * h)
    provinces.AttachTerrain();

var hydrology = HydrologyCatalog.BuildRaster(w, h);
provinces.AttachHydrology(hydrology);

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
    HasTerrainSurfaceSlots = provinces.TerrainSurfaceSlots is not null && provinces.TerrainSurfaceSlots.Length == w * h
};

if (!MapBootCache.TryWrite(cacheDir, fp, bundle, out var mapErr, includeTerrainSurfaceSlots: true))
    throw new InvalidOperationException("MapBootCache.TryWrite failed: " + mapErr);
if (!MapBootCache.TryRead(cacheDir, fp, w, h, out var restoredMap, out var mapReadErr))
    throw new InvalidOperationException("MapBootCache.TryRead verification failed: " + mapReadErr);
if (!restoredMap.HasTerrainSurfaceSlots || restoredMap.Provinces.TerrainSurfaceSlots.Length != w * h)
    throw new InvalidOperationException("map_boot_v2.bin missing expected TerrainSurfaceSlots!");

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

// 5. Pre-bake and read-back verify sprite_index_v1.json via SpriteCatalog.WritePrebakedIndex / TryReadPrebakedIndex
long spriteIndexBytes = 0;
int spriteIndexCount = 0;
int spriteShaderCount = 0;
var spriteIndexPath = Path.Combine(cacheDir, "sprite_index_v1.json");
var writeIdxMethod = typeof(SpriteCatalog).GetMethod("WritePrebakedIndex", flags);
if (writeIdxMethod is not null)
{
    var written = Convert.ToInt32(InvokeWithDefaults(writeIdxMethod, Path.Combine(coreRoot, "game"), spriteIndexPath) ?? 0);
    if (!File.Exists(spriteIndexPath) || written <= 0)
        throw new InvalidOperationException("SpriteCatalog.WritePrebakedIndex produced empty index: count=" + written);
    spriteIndexBytes = new FileInfo(spriteIndexPath).Length;
    var readIdxMethod = typeof(SpriteCatalog).GetMethod("TryReadPrebakedIndex", flags);
    if (readIdxMethod is not null)
    {
        var readArgs = new object[] { spriteIndexPath, 0, 0 };
        var ok = (bool)(readIdxMethod.Invoke(null, readArgs) ?? false);
        if (!ok) throw new InvalidOperationException("SpriteCatalog.TryReadPrebakedIndex verification failed!");
        spriteIndexCount = (int)readArgs[1];
        spriteShaderCount = (int)readArgs[2];
    }
    else
    {
        spriteIndexCount = written;
    }
}

var mapBytes = new FileInfo(Path.Combine(cacheDir, MapBootCache.FileName)).Length;
var hydroBytes = new FileInfo(Path.Combine(cacheDir, MapBootCache.HydrologyFileName)).Length;
var polBytes = new FileInfo(Path.Combine(cacheDir, MapBootCache.PoliticalRasterFileName)).Length;
var lakeBytes = new FileInfo(lakeFile).Length;
var bootRasterBytes = new FileInfo(bootRasterPath).Length;
Console.WriteLine("PREBAKE_M5_OK world_raster_boot_v1=" + bootRasterBytes + " B map_boot_v2=" + mapBytes + " B (terrainSlots=true) hydrology_v2=" + hydroBytes +
    " B political_rasters_v1=" + polBytes + " B lakes_boot_v1=" + lakeBytes +
    " B sprite_index_v1=" + spriteIndexBytes + " B (sprites=" + spriteIndexCount + " shaders=" + spriteShaderCount +
    ") fp=" + fp + " scale=" + politicalScale +
    " provinces=" + restoredMap.Provinces.ProvinceCount +
    " lakeR8=" + restoredHydro.LakeSdfR8.Length + " riverRgba8=" + restoredHydro.RiverCentreRgba8.Length +
    " plateCells=" + restoredPol.PlateProvinces.Length + " lakeMagic=0x" + lakeMagic.ToString("X8") +
    " ms=" + sw.ElapsedMilliseconds);
"@
        [IO.File]::WriteAllText((Join-Path $tmpBake 'Program.cs'), $progText, [Text.UTF8Encoding]::new($false))
        $dotnet64 = 'C:\Program Files\dotnet'
        if (Test-Path -LiteralPath (Join-Path $dotnet64 'dotnet.exe')) { $env:PATH = "$dotnet64;$env:PATH" }
        & dotnet run --project (Join-Path $tmpBake 'prebake.csproj') --nologo
        if ($LASTEXITCODE -ne 0) { throw "Pre-bake of M5 caches failed (exit $LASTEXITCODE)." }
    } finally {
        if (Test-Path -LiteralPath $tmpBake) { Remove-Item -LiteralPath $tmpBake -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# 5. Pack android_game_fs.zip (+ android_game_fs.version) using .NET 10 ApkZipTool (TRUE Method 0 STORED!)
Write-Host '== 4/4 building res://android_game_fs.zip (TRUE Method 0 STORED via .NET 10 ApkZipTool) ==' -ForegroundColor Cyan
$zipPath = Join-Path $shellRoot 'android_game_fs.zip'
$verPath = Join-Path $shellRoot 'android_game_fs.version'
$coreGameDir = Join-Path $resolvedCore 'game'

$excludedTopDirs = @('extensions', 'cache')
if ($ExcludeMusic) { $excludedTopDirs += 'music' }

# When pre-baked cache/sprite_index_v1.json is available, skip packing .pck-duplicated image assets
# under game/gfx/{flags,interface,globe,events,atmosphere,loading,leaders,portraits} (~122 MB / 4,400+ files!)
# while preserving all JSON/shader/model files and (optionally) terrain/water PNGs if still read from disk.
$hasSpriteIndex = Test-Path -LiteralPath $prebakedSpriteIndex
$pckDuplicatedGfxDirs = @('flags', 'interface', 'globe', 'events', 'atmosphere', 'loading', 'leaders', 'portraits')
if ($ExcludeTerrainLoosePngs) { $pckDuplicatedGfxDirs += @('terrain', 'water') }
$imageExts = @('.png', '.jpg', '.jpeg', '.webp', '.svg', '.bmp', '.tga', '.dds', '.ktx')

$packFiles = New-Object System.Collections.Generic.List[IO.FileInfo]
$skippedPckGfx = 0
foreach ($dir in Get-ChildItem -LiteralPath $coreGameDir -Directory) {
    if ($excludedTopDirs -contains $dir.Name) { continue }
    $isAudioDir = $dir.Name -in @('sound', 'music')
    $isGfxDir = $dir.Name -eq 'gfx'
    foreach ($f in Get-ChildItem -LiteralPath $dir.FullName -Recurse -File) {
        $extLower = $f.Extension.ToLowerInvariant()
        if ($extLower -in @('.import', '.bak', '.tmp', '.dll', '.exe', '.pdb')) { continue }
        if ($isAudioDir -and ($extLower -in @('.ogg', '.mp3', '.wav'))) { continue }
        if ($isGfxDir -and $hasSpriteIndex -and ($extLower -in $imageExts)) {
            $relFromGfx = $f.FullName.Substring($dir.FullName.Length + 1)
            $subDir = ($relFromGfx -split '[\\/]')[0].ToLowerInvariant()
            if ($pckDuplicatedGfxDirs -contains $subDir) {
                $skippedPckGfx++
                continue
            }
        }
        $packFiles.Add($f)
    }
}
foreach ($f in Get-ChildItem -LiteralPath $coreGameDir -File) {
    if ($f.Extension.ToLowerInvariant() -in @('.import', '.bak', '.tmp', '.dll', '.exe', '.pdb')) { continue }
    $packFiles.Add($f)
}

$totalBytes = ($packFiles | Measure-Object -Property Length -Sum).Sum
$hasMapCache = Test-Path -LiteralPath $prebakedMapCache
$hasHydroCache = Test-Path -LiteralPath $prebakedHydroCache
$hasPolCache = Test-Path -LiteralPath $prebakedPolCache
$hasLakeCache = Test-Path -LiteralPath $prebakedLakeCache
$hasBootRasterCache = Test-Path -LiteralPath $prebakedBootRasterCache
$mapCacheBytes = if ($hasMapCache) { (Get-Item -LiteralPath $prebakedMapCache).Length } else { 0 }
$hydroCacheBytes = if ($hasHydroCache) { (Get-Item -LiteralPath $prebakedHydroCache).Length } else { 0 }
$polCacheBytes = if ($hasPolCache) { (Get-Item -LiteralPath $prebakedPolCache).Length } else { 0 }
$lakeCacheBytes = if ($hasLakeCache) { (Get-Item -LiteralPath $prebakedLakeCache).Length } else { 0 }
$bootRasterCacheBytes = if ($hasBootRasterCache) { (Get-Item -LiteralPath $prebakedBootRasterCache).Length } else { 0 }
$spriteCacheBytes = if ($hasSpriteIndex) { (Get-Item -LiteralPath $prebakedSpriteIndex).Length } else { 0 }
$stamp = "$gameVersion-$coreCommit-$($packFiles.Count)-$totalBytes-v11-mb$mapCacheBytes-hy$hydroCacheBytes-pr$polCacheBytes-lk$lakeCacheBytes-wr$bootRasterCacheBytes-sp$spriteCacheBytes-music$([int](-not $ExcludeMusic))"
$existingStamp = if (Test-Path -LiteralPath $verPath) { (Get-Content -LiteralPath $verPath -Raw).Trim() } else { '' }

if (-not $ForceRepackZip -and (Test-Path -LiteralPath $zipPath) -and ($existingStamp -eq $stamp)) {
    $zipMb = [math]::Round((Get-Item -LiteralPath $zipPath).Length / 1MB, 1)
    Write-Host "  android_game_fs.zip up-to-date ($zipMb MB, $($packFiles.Count) files, skipped_pck_gfx=$skippedPckGfx, stamp=$stamp)" -ForegroundColor Green
} else {
    $storeExts = @('.png', '.jpg', '.jpeg', '.webp', '.ogg', '.mp3', '.zip', '.gz', '.woff2')
    $manifestLines = New-Object System.Collections.Generic.List[string] ($packFiles.Count + 8)
    $baseLen = $coreGameDir.Length + 1
    foreach ($f in $packFiles) {
        $entryName = $f.FullName.Substring($baseLen).Replace('\', '/')
        $mode = if ($storeExts -contains $f.Extension.ToLowerInvariant()) { 'S' } else { 'D' }
        $manifestLines.Add("$mode`t$entryName`t$($f.FullName)")
    }
    if ($hasMapCache) { $manifestLines.Add("D`tcache/map_boot_v2.bin`t$prebakedMapCache") }
    if ($hasHydroCache) { $manifestLines.Add("S`tcache/hydrology_v2.bin`t$prebakedHydroCache") }
    if ($hasPolCache) { $manifestLines.Add("S`tcache/political_rasters_v1.bin`t$prebakedPolCache") }
    if ($hasLakeCache) { $manifestLines.Add("S`tcache/lakes_boot_v1.bin`t$prebakedLakeCache") }
    if ($hasBootRasterCache) { $manifestLines.Add("S`tcache/world_raster_boot_v1.bin`t$prebakedBootRasterCache") }
    if ($hasSpriteIndex) { $manifestLines.Add("D`tcache/sprite_index_v1.json`t$prebakedSpriteIndex") }

    $tmpManifest = Join-Path $env:TEMP ('dof_fs_manifest_' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.tsv')
    try {
        [IO.File]::WriteAllLines($tmpManifest, $manifestLines, [Text.UTF8Encoding]::new($false))
        $dotnet64 = 'C:\Program Files\dotnet'
        if (Test-Path -LiteralPath (Join-Path $dotnet64 'dotnet.exe')) { $env:PATH = "$dotnet64;$env:PATH" }
        $zipToolProj = Join-Path $shellRoot 'Tools\ApkZipTool\ApkZipTool.csproj'
        & dotnet run --project $zipToolProj -c Release -- pack-fs $tmpManifest $zipPath
        if ($LASTEXITCODE -ne 0) { throw "ApkZipTool pack-fs failed (exit $LASTEXITCODE)." }
    } finally {
        if (Test-Path -LiteralPath $tmpManifest) { Remove-Item -LiteralPath $tmpManifest -Force -ErrorAction SilentlyContinue }
    }
    [IO.File]::WriteAllText($verPath, $stamp + "`n", [Text.UTF8Encoding]::new($false))
    $zipMb = [math]::Round((Get-Item -LiteralPath $zipPath).Length / 1MB, 1)
    Write-Host "  packed android_game_fs.zip ($zipMb MB, $($packFiles.Count) files, skipped_pck_gfx=$skippedPckGfx, stamp=$stamp)" -ForegroundColor Green
}

# 3b. Sync native Rust SIMD libraries (libdof_kernels.so) for arm64-v8a & x86_64
Write-Host '== 3b/4 syncing native_libs (libdof_kernels.so) ==' -ForegroundColor Cyan
$coreNativeStage = Join-Path $resolvedCore 'tmp_logs\native_kernels\android'
$coreNativeSrc = Join-Path $resolvedCore 'native\dof_kernels'
$coreBuildKernels = Join-Path $resolvedCore 'Tools\build-native-kernels.ps1'
$needNativeRebuild = $false
foreach ($abi in @('arm64-v8a', 'x86_64')) {
    $stagedSo = Join-Path $coreNativeStage "$abi\libdof_kernels.so"
    if (-not (Test-Path -LiteralPath $stagedSo)) {
        $needNativeRebuild = $true
        break
    }
    if (Test-Path -LiteralPath $coreNativeSrc) {
        $soTime = (Get-Item -LiteralPath $stagedSo).LastWriteTimeUtc
        $newerSrc = Get-ChildItem -LiteralPath $coreNativeSrc -Recurse -Include '*.rs','Cargo.toml' -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTimeUtc -gt $soTime } | Select-Object -First 1
        if ($newerSrc) { $needNativeRebuild = $true; break }
    }
}
if ($needNativeRebuild -and (Test-Path -LiteralPath $coreBuildKernels)) {
    $cargoCheck = Get-Command cargo -ErrorAction SilentlyContinue
    if (-not $cargoCheck -and (Test-Path (Join-Path $env:USERPROFILE '.cargo\bin\cargo.exe'))) {
        $env:PATH = (Join-Path $env:USERPROFILE '.cargo\bin') + ';' + $env:PATH
        $cargoCheck = Get-Command cargo -ErrorAction SilentlyContinue
    }
    if ($cargoCheck) {
        Write-Host '  rebuilding stale/missing Android libdof_kernels.so via Tools\build-native-kernels.ps1...' -ForegroundColor DarkCyan
        & $coreBuildKernels -Targets android -SkipTest -AndroidRepo $shellRoot
        if ($LASTEXITCODE -ne 0) { throw "build-native-kernels.ps1 failed (exit $LASTEXITCODE)." }
    }
}
foreach ($abi in @('arm64-v8a', 'x86_64')) {
    $stagedSo = Join-Path $coreNativeStage "$abi\libdof_kernels.so"
    if (Test-Path -LiteralPath $stagedSo) {
        $destDir = Join-Path $shellRoot "native_libs\$abi"
        New-Item -ItemType Directory -Force -Path $destDir | Out-Null
        $destSo = Join-Path $destDir 'libdof_kernels.so'
        Copy-Item -LiteralPath $stagedSo -Destination $destSo -Force
        $gradleMainDir = Join-Path $shellRoot 'android\build\src\main'
        if (Test-Path -LiteralPath $gradleMainDir) {
            $jniDir = Join-Path $gradleMainDir "jniLibs\$abi"
            New-Item -ItemType Directory -Force -Path $jniDir | Out-Null
            Copy-Item -LiteralPath $stagedSo -Destination (Join-Path $jniDir 'libdof_kernels.so') -Force
        }
        $kb = [math]::Round((Get-Item -LiteralPath $destSo).Length / 1KB, 1)
        Write-Host "  native_libs/$abi/libdof_kernels.so ($kb KB)" -ForegroundColor Green
    } else {
        Write-Warning "Missing staged native kernel '$stagedSo'; APK will use C# fallback for $abi."
    }
}

Write-Host 'Core sync complete.' -ForegroundColor Green
exit 0
