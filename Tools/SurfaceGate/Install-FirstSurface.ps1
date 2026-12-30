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
$picker = @'
    // Godot 4.8 maps unknown file extensions and application/octet-stream to */*.
    // Android requires a concrete type for creation. Keep OPEN_DOCUMENT unfiltered.
    @Override
    @SuppressWarnings("deprecation")
    public void startActivityForResult(android.content.Intent request, int code) {
        if (isCampaignExport(request, code)) {
            request = new android.content.Intent(request)
                    .setDataAndType(request.getData(), "application/octet-stream");
        }
        super.startActivityForResult(request, code);
    }

    private static boolean isCampaignExport(android.content.Intent request, int code) {
        // FilePicker.FILE_PICKER_REQUEST in the pinned 4.8 template.
        if (code != 1000 || !android.content.Intent.ACTION_CREATE_DOCUMENT.equals(request.getAction())) return false;
        if (!"*/*".equals(request.getType())) return false;
        String title = request.getStringExtra(android.content.Intent.EXTRA_TITLE);
        return title != null && title.startsWith("Deal-or-Force-") && title.endsWith(".dofsave");
    }
'@
$utf8 = New-Object Text.UTF8Encoding($false)
if (!$body.Contains($marker) -or $body.IndexOf($marker) -ne $body.LastIndexOf($marker)) {
    throw 'GodotApp.java has changed. Check its fragment factory before exporting.'
}
$original = $body
if (!$body.Replace([string][char]13,'').Contains($factory.Replace([string][char]13,''))) {
    if ($body.Contains('initGodotInstance(')) { throw 'Another fragment factory is present in the Android template.' }
    $body = $body.Replace($marker, $marker + [Environment]::NewLine + $factory)
}
if (!$body.Replace([string][char]13,'').Contains($picker.Replace([string][char]13,''))) {
    if ($body -match '\bstartActivityForResult\s*\(' -or $body.Contains('isCampaignExport(')) {
        throw 'Another activity handler is present in the Android template.'
    }
    $body = $body.Replace($marker, $marker + [Environment]::NewLine + $picker)
}
if ($body -cne $original) {
    [IO.File]::WriteAllText($source, $body, $utf8)
}
$target = Join-Path $package 'FirstSurfaceFragment.java'
$code = [IO.File]::ReadAllText($fragment)
if (!(Test-Path -LiteralPath $target) -or [IO.File]::ReadAllText($target) -cne $code) {
    [IO.File]::WriteAllText($target, $code, $utf8)
}
