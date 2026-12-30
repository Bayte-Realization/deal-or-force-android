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
$oldStart = @'
    @Override
    @SuppressWarnings("deprecation")
    public void startActivityForResult(android.content.Intent request, int code) {
        if (isCampaignExport(request, code)) {
            request = new android.content.Intent(request)
                    .setDataAndType(request.getData(), "application/octet-stream");
        }
        super.startActivityForResult(request, code);
    }
'@
$start = @'
    @Override
    @SuppressWarnings("deprecation")
    public void startActivityForResult(android.content.Intent request, int code) {
        boolean exporting = isCampaignExport(request, code);
        if (exporting) {
            request = new android.content.Intent(request)
                    .setDataAndType(request.getData(), "application/octet-stream");
        }
        try {
            super.startActivityForResult(request, code);
        } catch (android.content.ActivityNotFoundException missing) {
            if (!isDocumentPicker(request, code, exporting)) throw missing;
            // Deliver the normal cancellation through GodotActivity and the rendering thread.
            runOnUiThread(() -> onActivityResult(code, android.app.Activity.RESULT_CANCELED, null));
        }
    }

    private static boolean isDocumentPicker(android.content.Intent request, int code, boolean exporting) {
        if (code != 1000 || !request.hasCategory(android.content.Intent.CATEGORY_OPENABLE)) return false;
        if (request.hasExtra(android.content.Intent.EXTRA_ALLOW_MULTIPLE)
                || request.hasExtra(android.content.Intent.EXTRA_MIME_TYPES)) return false;
        return exporting || (android.content.Intent.ACTION_OPEN_DOCUMENT.equals(request.getAction())
                && "*/*".equals(request.getType()));
    }
'@
$guards = @'
    private static boolean isCampaignExport(android.content.Intent request, int code) {
        // FilePicker.FILE_PICKER_REQUEST in the pinned 4.8 template.
        if (code != 1000 || !android.content.Intent.ACTION_CREATE_DOCUMENT.equals(request.getAction())) return false;
        if (!"*/*".equals(request.getType())) return false;
        String title = request.getStringExtra(android.content.Intent.EXTRA_TITLE);
        return title != null && title.startsWith("Deal-or-Force-") && title.endsWith(".dofsave");
    }
'@
$prefix = @'
    // Godot 4.8 maps unknown file extensions and application/octet-stream to */*.
    // Android requires a concrete type for creation. Keep OPEN_DOCUMENT unfiltered.
'@
$oldPicker = (@($prefix, $oldStart, '', $guards) -join "`n").Replace([string][char]13, '')
$picker = (@($prefix, $start, '', $guards) -join [Environment]::NewLine)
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
    # Upgrade only the exact prior hook, preserving line endings elsewhere in the template.
    $prior = $oldPicker
    if (!$body.Contains($prior)) { $prior = $oldPicker.Replace("`n", "`r`n") }
    $rest = $body.Replace($prior, '')
    if ($rest -match '\bstartActivityForResult\s*\(' -or $rest -match '\b(isCampaignExport|isDocumentPicker)\s*\(' -or
        $body.IndexOf($prior) -ne $body.LastIndexOf($prior)) {
        throw 'Another activity handler is present in the Android template.'
    }
    if ($body.Contains($prior)) { $body = $body.Replace($prior, $picker) }
    else { $body = $body.Replace($marker, $marker + [Environment]::NewLine + $picker) }
}
if ($body -cne $original) {
    [IO.File]::WriteAllText($source, $body, $utf8)
}
$target = Join-Path $package 'FirstSurfaceFragment.java'
$code = [IO.File]::ReadAllText($fragment)
if (!(Test-Path -LiteralPath $target) -or [IO.File]::ReadAllText($target) -cne $code) {
    [IO.File]::WriteAllText($target, $code, $utf8)
}
