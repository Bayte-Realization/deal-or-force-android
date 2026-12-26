param([Parameter(Mandatory)][string]$GradleBuild)
$ErrorActionPreference = 'Stop'
$package = Join-Path $GradleBuild 'dataLib\src\main\java\com\godot\game'
$source = Join-Path $package 'GodotApp.java'
$fragment = Join-Path $PSScriptRoot 'FirstSurfaceFragment.java'
$body = [IO.File]::ReadAllText($source)
$marker = 'public class GodotApp extends GodotActivity {'
$factory = @'
    @Override
    protected org.godotengine.godot.GodotFragment initGodotInstance() {
        return new FirstSurfaceFragment();
    }
'@
$utf8 = New-Object Text.UTF8Encoding($false)
if (!$body.Contains($marker) -or $body.IndexOf($marker) -ne $body.LastIndexOf($marker)) {
    throw 'GodotApp.java has changed. Check its fragment factory before exporting.'
}
if (!$body.Replace([string][char]13,'').Contains($factory.Replace([string][char]13,''))) {
    if ($body.Contains('initGodotInstance(')) { throw 'Another fragment factory is present in the Android template.' }
    $body = $body.Replace($marker, $marker + [Environment]::NewLine + $factory)
    [IO.File]::WriteAllText($source, $body, $utf8)
}
$target = Join-Path $package 'FirstSurfaceFragment.java'
$code = [IO.File]::ReadAllText($fragment)
if (!(Test-Path -LiteralPath $target) -or [IO.File]::ReadAllText($target) -cne $code) {
    [IO.File]::WriteAllText($target, $code, $utf8)
}
