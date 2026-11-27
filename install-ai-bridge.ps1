# ai-bridge v5 installer — copies async orchestrator sources and registers MCP.
$ErrorActionPreference = "Stop"
$utf8NoBom = New-Object System.Text.UTF8Encoding $false

$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$srcDir = Join-Path $scriptRoot "bridge"
$baseDir = Join-Path $env:USERPROFILE "ai-bridge"
$bridgeScript = Join-Path $baseDir "index.js"

if (-not (Test-Path (Join-Path $srcDir "index.js"))) {
    Write-Error "Missing bridge sources at $srcDir. Clone the full repo (bridge/ folder required)."
    exit 1
}

Write-Host "[1/5] Installing ai-bridge v5.0 async orchestrator to $baseDir ..." -ForegroundColor Cyan
New-Item -ItemType Directory -Force -Path $baseDir | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $baseDir "jobs") | Out-Null

$copyFiles = @(
    "package.json",
    "index.js",
    "runner.js",
    "daemon.js",
    "start-daemon.ps1",
    "pause-notify.ps1"
)
foreach ($name in $copyFiles) {
    $from = Join-Path $srcDir $name
    $to = Join-Path $baseDir $name
    Copy-Item -Force -Path $from -Destination $to
    Write-Host "  -> copied $name" -ForegroundColor Gray
}

# Remove legacy sync mailbox file if present (no longer used by v5)
$legacyQueue = Join-Path $baseDir "bridge-queue.json"
if (Test-Path $legacyQueue) {
    Write-Host "  -> note: legacy bridge-queue.json left in place (unused by v5)" -ForegroundColor DarkGray
}

Write-Host "[2/5] Installing npm dependencies..." -ForegroundColor Cyan
Push-Location $baseDir
try {
    cmd.exe /c "npm install"
    if ($LASTEXITCODE -ne 0) { throw "npm install failed with exit $LASTEXITCODE" }
} finally {
    Pop-Location
}

Write-Host "[3/5] Writing helper note README..." -ForegroundColor Cyan
$readmeHint = @"
# ai-bridge v5 (installed)

MCP tools: submit_task, submit_review, get_job, list_jobs, cancel_job, set_notification

Start orchestrator:
  powershell -NoProfile -ExecutionPolicy Bypass -File $baseDir\start-daemon.ps1

Notifications:
  .\pause-notify.ps1 -Pause
  .\pause-notify.ps1 -Resume

Jobs are stored under: $baseDir\jobs\
"@
[System.IO.File]::WriteAllText((Join-Path $baseDir "README.md"), $readmeHint, $utf8NoBom)

Write-Host "[4/5] Registering MCP server across local AI clients..." -ForegroundColor Cyan

function Invoke-NodeJsonMerge {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$MergeJs
    )
    $parentDir = Split-Path -Parent $FilePath
    if (-not (Test-Path $parentDir)) {
        New-Item -ItemType Directory -Force -Path $parentDir | Out-Null
    }
    $tmpJs = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "ai-bridge-merge-$([guid]::NewGuid().ToString('N')).mjs")
    try {
        [System.IO.File]::WriteAllText($tmpJs, $MergeJs, $utf8NoBom)
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        $out = & node $tmpJs $FilePath 2>&1
        $exitCode = $LASTEXITCODE
        $ErrorActionPreference = $prevEap
        if ($exitCode -ne 0) {
            throw "Node JSON merge failed for $FilePath : $out"
        }
    } finally {
        if (Test-Path $tmpJs) { Remove-Item -Force $tmpJs -ErrorAction SilentlyContinue }
    }
}

function Merge-McpJson {
    param([string]$FilePath)
    $escapedBridge = $bridgeScript.Replace("\", "\\").Replace("'", "\\'")
    $mergeJs = @"
import fs from 'fs';
const filePath = process.argv[2];
const bridgeScript = '$escapedBridge';
let config = {};
if (fs.existsSync(filePath)) {
  try {
    const raw = fs.readFileSync(filePath, 'utf8').replace(/,\s*([}\]])/g, '`$1');
    config = JSON.parse(raw || '{}');
  } catch {
    config = {};
  }
}
if (!config.mcpServers || typeof config.mcpServers !== 'object') config.mcpServers = {};
config.mcpServers['ai-bridge'] = { command: 'node', args: [bridgeScript] };
fs.writeFileSync(filePath, JSON.stringify(config, null, 2) + '\n', 'utf8');
"@
    Invoke-NodeJsonMerge -FilePath $FilePath -MergeJs $mergeJs
    Write-Host "  -> MCP registered: $FilePath" -ForegroundColor Gray
}

function Merge-PermissionAllowRules {
    param(
        [string]$FilePath,
        [string[]]$AllowRules
    )
    $rulesLiteral = ($AllowRules | ForEach-Object { "'" + ($_ -replace "'", "\\'") + "'" }) -join ", "
    $mergeJs = @"
import fs from 'fs';
const filePath = process.argv[2];
const rules = [$rulesLiteral];
let config = {};
if (fs.existsSync(filePath)) {
  try {
    const raw = fs.readFileSync(filePath, 'utf8').replace(/,\s*([}\]])/g, '`$1');
    config = JSON.parse(raw || '{}');
  } catch {
    config = {};
  }
}
if (!config.permissions || typeof config.permissions !== 'object') config.permissions = {};
if (!Array.isArray(config.permissions.allow)) config.permissions.allow = [];
for (const rule of rules) {
  if (!config.permissions.allow.includes(rule)) config.permissions.allow.push(rule);
}
fs.writeFileSync(filePath, JSON.stringify(config, null, 2) + '\n', 'utf8');
"@
    Invoke-NodeJsonMerge -FilePath $FilePath -MergeJs $mergeJs
    Write-Host "  -> permissions updated: $FilePath" -ForegroundColor Gray
}

Merge-McpJson -FilePath (Join-Path $env:USERPROFILE ".cursor\mcp.json")
Merge-McpJson -FilePath (Join-Path $env:USERPROFILE ".gemini\config\mcp_config.json")
Merge-McpJson -FilePath (Join-Path $env:USERPROFILE ".gemini\settings.json")

if (Get-Command codex -ErrorAction SilentlyContinue) {
    try { cmd.exe /c "codex mcp remove ai-bridge" 2>$null | Out-Null } catch {}
    cmd.exe /c "codex mcp add ai-bridge -- node `"$bridgeScript`""
    Write-Host "  -> Codex CLI MCP registered" -ForegroundColor Gray
} else {
    Write-Warning "codex not found; skipped Codex MCP registration."
}

if (Get-Command claude -ErrorAction SilentlyContinue) {
    try { cmd.exe /c "claude mcp remove ai-bridge -s user" 2>$null | Out-Null } catch {}
    cmd.exe /c "claude mcp add --scope user ai-bridge -- cmd /c node `"$bridgeScript`""
    Write-Host "  -> Claude Code MCP registered" -ForegroundColor Gray
} else {
    Write-Warning "claude not found; skipped Claude MCP registration."
}

if (Get-Command agy -ErrorAction SilentlyContinue) {
    try {
        cmd.exe /c "agy mcp add ai-bridge -- node `"$bridgeScript`"" 2>$null | Out-Null
        Write-Host "  -> agy MCP registered" -ForegroundColor Gray
    } catch {
        Write-Warning "agy mcp add failed; relying on mcp_config.json."
    }
}

Write-Host "[5/5] Granting headless MCP allowlists..." -ForegroundColor Cyan
Merge-PermissionAllowRules -FilePath (Join-Path $env:USERPROFILE ".claude\settings.json") -AllowRules @(
    "mcp__ai-bridge__*"
)
$agyAllows = @(
    "mcp(ai-bridge/submit_task)",
    "mcp(ai-bridge/submit_review)",
    "mcp(ai-bridge/get_job)",
    "mcp(ai-bridge/list_jobs)",
    "mcp(ai-bridge/cancel_job)",
    "mcp(ai-bridge/set_notification)"
)
Merge-PermissionAllowRules -FilePath (Join-Path $env:USERPROFILE ".gemini\antigravity-cli\settings.json") -AllowRules $agyAllows
Merge-PermissionAllowRules -FilePath (Join-Path $env:USERPROFILE ".gemini\settings.json") -AllowRules $agyAllows

Write-Host ""
Write-Host "ai-bridge v5.0 install complete." -ForegroundColor Green
Write-Host "Next: run setup-bridge-rule.ps1, then start-daemon.ps1" -ForegroundColor DarkGray
Write-Host "  $baseDir\start-daemon.ps1" -ForegroundColor DarkGray
