# Godot sends a notification followed by Window.GoBackRequested for one system Back.
param([Parameter(Mandatory = $true)][string]$CoreDir)
$ErrorActionPreference = 'Stop'
$shellRoot = Split-Path -Parent $PSScriptRoot

if (!(Select-String -Quiet -LiteralPath (Join-Path $shellRoot 'project.godot') -Pattern '^config/quit_on_go_back=false$')) {
    throw 'Android must allow the foreground screen to consume Back.'
}
$exit = Get-Content -Raw -LiteralPath (Join-Path $CoreDir 'Scripts/Boot/ApplicationExit.cs')
if ([regex]::Matches($exit, '\.GoBackRequested\s*\+=').Count -ne 1 -or $exit -notmatch 'Key\.Escape') {
    throw 'The core must translate Back to Escape once per window.'
}
foreach ($file in 'MainMenuScene.cs','DealOrForceGame.cs') {
    if (!(Select-String -Quiet -LiteralPath (Join-Path $CoreDir "Scripts/$file") -SimpleMatch 'ApplicationExit.Ensure(this)')) {
        throw "The shared Back handler is missing in $file."
    }
}
$sources = Get-ChildItem -LiteralPath (Join-Path $shellRoot 'AndroidScripts') -Filter '*.cs' -File -Recurse
if ($sources | Select-String -Pattern '\bNotificationWMGoBackRequest\b|\.GoBackRequested\s*\+=') {
    throw 'The Android shell would handle Back a second time.'
}
Write-Host 'PASS Android Back uses the shared window handler in menu and campaign.'
