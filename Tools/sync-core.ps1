# Deal or Force Android Thin-Shell — Core Sync & Submodule Helper
#
# Resolves $(DoFCoreDir) (either ./core git submodule or sibling ../deal-or-force-godot-4-8),
# verifies all required pure-C# simulation & platform files exist, and optionally initializes
# or updates the `core` git submodule.
#
# Compatible with both Windows PowerShell 5.1 and pwsh 7+.

param(
    [string]$CoreDir = $env:DOF_CORE_DIR,
    [string]$InitSubmoduleUrl,
    [switch]$UpdateSubmodule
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
    'Scripts\GamePaths.cs',
    'Scripts\Simulation\SimulationCore.cs',
    'Scripts\Simulation\StructuredData.Dependencies.props',
    'Scripts\Modding\ModContracts.cs',
    'Scripts\Modding\ModOperations.cs',
    'Scripts\Rules\DealOrForce.Rules.fsproj',
    'Scripts\Platform\PlatformProfile.cs',
    'Scripts\Platform\TouchTapMode.cs',
    'Scripts\Platform\TouchGestureMath.cs',
    'Scripts\Platform\MobileTextAdapter.cs',
    'Scripts\Platform\GodotPlatformBridge.cs',
    'Scripts\Input\TouchCameraAdapter.cs'
)

Write-Host ''
Write-Host '=== Deal or Force Android: Core Link Check ===' -ForegroundColor Cyan
Write-Host "Shell root : $shellRoot" -ForegroundColor DarkGray
Write-Host "DoFCoreDir : $resolvedCore" -ForegroundColor DarkGray

$missing = @()
foreach ($rel in $required) {
    $full = Join-Path $resolvedCore $rel
    if (Test-Path -LiteralPath $full) {
        Write-Host ("  [OK]   $rel") -ForegroundColor Green
    } else {
        Write-Host ("  [MISS] $rel") -ForegroundColor Red
        $missing += $rel
    }
}

if ($missing.Count -gt 0) {
    Write-Host ''
    throw "Core verification failed ($($missing.Count) missing files under $resolvedCore). Pass -CoreDir <path> or -InitSubmoduleUrl <git-url>."
}

$coreCommit = ''
if (Test-Path -LiteralPath (Join-Path $resolvedCore '.git')) {
    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $coreCommit = (& git -C $resolvedCore rev-parse --short HEAD 2>&1 | Select-Object -Last 1).ToString().Trim()
    } finally {
        $ErrorActionPreference = $prevErr
    }
}
if ($coreCommit) {
    Write-Host "Core HEAD  : $coreCommit" -ForegroundColor Cyan
}
Write-Host 'Core link verified cleanly.' -ForegroundColor Green
exit 0
