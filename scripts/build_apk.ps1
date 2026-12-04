<#
.SYNOPSIS
  Builds a universal signed release APK for CafeGO Order with .env secrets injected.
#>
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  if (-not (Test-Path '.env')) {
    throw '.env file not found. Copy .env.example to .env and fill in credentials first.'
  }

  Write-Host '==> Building universal release APK (CafeGO-Order.apk)...' -ForegroundColor Cyan
  flutter build apk --release --dart-define-from-file=.env
  if ($LASTEXITCODE -ne 0) {
    throw "flutter build apk failed with exit code $LASTEXITCODE"
  }

  $srcApk = Join-Path $root 'build\app\outputs\flutter-apk\app-release.apk'
  $outApk = Join-Path $root 'build\CafeGO-Order.apk'
  Copy-Item $srcApk $outApk -Force

  $sizeMb = [math]::Round((Get-Item $outApk).Length / 1MB, 2)
  $sha256 = (Get-FileHash $outApk -Algorithm SHA256).Hash

  Write-Host ''
  Write-Host "APK Ready: $outApk ($sizeMb MB)" -ForegroundColor Green
  Write-Host "SHA-256:   $sha256" -ForegroundColor Gray
} finally {
  Pop-Location
}
