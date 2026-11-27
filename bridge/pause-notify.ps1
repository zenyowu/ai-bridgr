param(
    [switch]$Pause,
    [switch]$Resume
)

$ErrorActionPreference = "Stop"
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
$stateFile = Join-Path $env:USERPROFILE "ai-bridge\notify-state.json"

if ($Pause -and $Resume) {
    Write-Error "Use either -Pause or -Resume, not both."
    exit 1
}
if (-not $Pause -and -not $Resume) {
    Write-Host "Usage: .\pause-notify.ps1 -Pause | -Resume" -ForegroundColor Yellow
    exit 0
}

$bridgeDir = Split-Path -Parent $stateFile
if (-not (Test-Path $bridgeDir)) {
    New-Item -ItemType Directory -Force -Path $bridgeDir | Out-Null
}

$state = @{
    paused    = [bool]$Pause
    updatedAt = (Get-Date).ToString("o")
} | ConvertTo-Json -Depth 3

[System.IO.File]::WriteAllText($stateFile, $state, $utf8NoBom)

if ($Pause) {
    Write-Host "ai-bridge notifications paused." -ForegroundColor Yellow
} else {
    Write-Host "ai-bridge notifications resumed." -ForegroundColor Green
}
