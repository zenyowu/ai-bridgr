$ErrorActionPreference = "Stop"
$daemonPath = Join-Path $env:USERPROFILE "ai-bridge\daemon.js"

if (-not (Test-Path $daemonPath)) {
    Write-Error "Missing $daemonPath — run install-ai-bridge.ps1 first."
    exit 1
}

Write-Host "Starting ai-bridge orchestrator daemon..." -ForegroundColor Cyan
Start-Process -FilePath "node" -ArgumentList "`"$daemonPath`"" -WindowStyle Minimized
Write-Host "ai-bridge daemon started in a minimized window." -ForegroundColor Green
