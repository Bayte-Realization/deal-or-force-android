# Creates the upload key Google Play asks for. Run it yourself, once: keytool asks for the password
# and nothing here stores, prints or passes it on.
#
# The key lives OUTSIDE the repository. Copy the file and the password somewhere safe: with Play App
# Signing a lost upload key can be replaced through Google support, but only after a wait.
#
# Compatible with both Windows PowerShell 5.1 and pwsh 7+.

param([string]$KeyFile = (Join-Path $env:USERPROFILE 'DealOrForce-keys\upload.keystore'))

$ErrorActionPreference = 'Stop'
if (Test-Path -LiteralPath $KeyFile) { throw "$KeyFile already exists; an upload key is made once." }

$keytool = $null
foreach ($root in @($env:JAVA_HOME, 'C:\Program Files\Microsoft\jdk-17.0.13.11-hotspot')) {
    if ($root -and (Test-Path -LiteralPath (Join-Path $root 'bin\keytool.exe'))) { $keytool = Join-Path $root 'bin\keytool.exe'; break }
}
if (-not $keytool) { throw 'keytool.exe not found (winget install Microsoft.OpenJDK.17).' }

New-Item -ItemType Directory -Force -Path (Split-Path -Parent $KeyFile) | Out-Null
Write-Host 'keytool asks for a password (twice) and a few names; the names may be left empty.' -ForegroundColor Cyan
& $keytool -genkeypair -v -keystore $KeyFile -alias upload -keyalg RSA -keysize 4096 -validity 10950 -dname 'CN=Bayte Realization, O=Bayte Realization'
if ($LASTEXITCODE -ne 0) { throw "keytool failed (exit $LASTEXITCODE)." }
Write-Host "Upload key: $KeyFile (alias upload). Keep a copy of it and of the password." -ForegroundColor Green
