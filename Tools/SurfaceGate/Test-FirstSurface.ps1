param(
    [string]$Template = (Join-Path $env:APPDATA 'Godot\export_templates\4.8.stable.mono\android_source.zip'),
    [string]$Scratch = (Join-Path ([IO.Path]::GetTempPath()) ('dof-surface-' + [guid]::NewGuid().ToString('N')))
)
$ErrorActionPreference = 'Stop'
if (Test-Path -LiteralPath $Scratch) { throw 'Test requires a new scratch directory.' }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$path = 'dataLib/src/main/java/com/godot/game/GodotApp.java'
$source = Join-Path $Scratch $path
$package = Split-Path -Parent $source
$install = Join-Path $PSScriptRoot 'Install-FirstSurface.ps1'
$fragment = Join-Path $package 'FirstSurfaceFragment.java'
New-Item -ItemType Directory -Path $package -Force | Out-Null
$zip = [IO.Compression.ZipFile]::OpenRead($Template)
try {
    $entry = $zip.GetEntry($path)
    if (!$entry) { throw "Missing $path in the installed template." }
    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $source)
} finally {
    $zip.Dispose()
}
$stock = [IO.File]::ReadAllText($source)
& $install -GradleBuild $Scratch
$once = [IO.File]::ReadAllText($source)
if ([regex]::Matches($once, 'new FirstSurfaceFragment\(\)').Count -ne 1) { throw 'Factory count mismatch.' }
if ([regex]::Matches($once, 'void startActivityForResult\(').Count -ne 1 -or
    !$once.Contains('android.content.Intent.ACTION_CREATE_DOCUMENT') -or
    !$once.Contains('application/octet-stream') -or !$once.Contains('.dofsave')) {
    throw 'Missing or duplicate save picker adapter.'
}
foreach ($needle in @(
    'android.content.ActivityNotFoundException missing',
    'if (!isDocumentPicker(request, code, exporting)) throw missing;',
    'android.content.Intent.ACTION_OPEN_DOCUMENT.equals(request.getAction())',
    'android.content.Intent.CATEGORY_OPENABLE',
    'onActivityResult(code, android.app.Activity.RESULT_CANCELED, null)'
)) {
    if (!$once.Contains($needle)) { throw "Missing document picker fallback: $needle" }
}
if ([IO.File]::ReadAllText($fragment) -cne [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'FirstSurfaceFragment.java'))) {
    throw 'Wrong fragment in Gradle project.'
}
& $install -GradleBuild $Scratch
if ([IO.File]::ReadAllText($source) -cne $once) { throw 'A second export changed the factory.' }
foreach ($test in @(
    @{ Body = $stock.Replace('class GodotApp ', 'class Renamed '); Error = 'GodotApp.java has changed*' }
    @{ Body = $stock + ' // void startActivityForResult(' ; Error = 'Another activity handler*' }
    @{ Body = $stock + ' // isDocumentPicker(' ; Error = 'Another activity handler*' }
    @{ Body = $stock + $stock; Error = 'GodotApp.java has changed*' }
    @{ Body = $stock + ' // initGodotInstance()'; Error = 'Another fragment factory*' }
)) {
    [IO.File]::WriteAllText($source, $test.Body)
    try { & $install -GradleBuild $Scratch; throw 'Unexpectedly patched an incompatible template.' }
    catch { if ($_.Exception.Message -notlike $test.Error) { throw } }
    if ([IO.File]::ReadAllText($source) -cne $test.Body) { throw 'Altered incompatible template.' }
}
Write-Host 'PASS FirstSurface factory, engine fragment, document picker fallback, repeated export, class rename, duplicate class and factory conflict.'
