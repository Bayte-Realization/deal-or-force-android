# The bundle for Google Play, signed with the upload key. Run it yourself: it asks for the password,
# hands it to this one build through the environment and forgets it afterwards.
#
#   powershell -ExecutionPolicy Bypass -File Tools\build-play.ps1 -CoreDir "D:\Godot Projects\deal-or-force-godot-4-8"
#
# Compatible with both Windows PowerShell 5.1 and pwsh 7+.

param(
    [string]$CoreDir = $env:DOF_CORE_DIR,
    [string]$Godot = $env:GODOT_EXECUTABLE,
    [string]$KeyFile = (Join-Path $env:USERPROFILE 'DealOrForce-keys\upload.keystore'),
    [string]$Alias = 'upload'
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $KeyFile -PathType Leaf)) { throw "No upload key at $KeyFile; make it with Tools\make-upload-key.ps1." }

$secure = Read-Host -AsSecureString "Password of $KeyFile"
$pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try {
    $env:GODOT_ANDROID_KEYSTORE_RELEASE_PATH = $KeyFile
    $env:GODOT_ANDROID_KEYSTORE_RELEASE_USER = $Alias
    $env:GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    $build = @{ Release = $true }
    if ($CoreDir) { $build['CoreDir'] = $CoreDir }
    if ($Godot) { $build['Godot'] = $Godot }
    & (Join-Path $PSScriptRoot 'build-apk.ps1') @build
} finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    Remove-Item Env:GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD, Env:GODOT_ANDROID_KEYSTORE_RELEASE_USER, Env:GODOT_ANDROID_KEYSTORE_RELEASE_PATH -ErrorAction SilentlyContinue
}
