$ErrorActionPreference = "Stop"
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
$baseDir = Join-Path $env:USERPROFILE "ai-bridge"

$dirs = @(
  $baseDir,
  (Join-Path $env:USERPROFILE ".cursor\rules"),
  (Join-Path $env:USERPROFILE ".claude"),
  (Join-Path $env:USERPROFILE ".codex"),
  (Join-Path $env:USERPROFILE ".gemini")
)
foreach ($d in $dirs) {
  New-Item -ItemType Directory -Force -Path $d | Out-Null
}

$coreRules = @'
# Global multi-AI collaboration rules (ai-bridge v5 async protocol)

## 1. Language
- Conversations, review comments, and summaries: Traditional Chinese.
- Code comments, git commits, and logs: English.

## 2. ai-bridge v5 — async jobs only (no long sync asks)
MCP tools: `submit_task`, `submit_review`, `get_job`, `list_jobs`, `cancel_job`, `set_notification`.

### Hard rules
1. **Never block on another AI.** Do not wait inside one tool call for a full agent run. Always `submit_*` then `get_job` (or tell the user the job id).
2. **Default silence.** After normal coding, finish and report. Do NOT submit reviews/tasks unless the user uses a trigger keyword below.
3. **No nested delegation.** If the prompt contains `[SYSTEM: ai-bridge async`, you are a worker: complete the work and stop. Never call submit_* / ask_*.
4. **Lead AI applies fixes.** Reviewers are read-only. After `submit_review` completes, YOU (the lead) decide whether to patch (max 2 rounds).

### Keyword triggers
- **「請互審」 / 「進行互審」**: `submit_review` with 1 suitable reviewer (e.g. claude or chatgpt). Poll `get_job(parentId)`. If findings are valid, fix (max 2 rounds) and summarize.
- **「三方會審」 / 「多方評估」**: `submit_review` with the other three roles. Poll parent job; present a comparison table + recommendation. Do not auto-edit unless the user asks.
- **「問 Claude」 / 「問 ChatGPT」 / 「問 agy」 / 「叫 Cursor 改」**: `submit_task` to that target (`allowWrite=true` only for Cursor-edit requests). Return job id; poll `get_job`.
- **「檢查任務」 / 「收信」**: `list_jobs` for recent completed/failed jobs and summarize actionable results.
- **「暫停通知」 / 「恢復通知」**: `set_notification(paused=true|false)`.

### Why async
Synchronous cross-AI MCP calls almost always hit host timeouts. The orchestrator daemon runs workers with a wall-clock budget; MCP only enqueues and reads status.
'@

$cursorTemplate = @'
---
description: Global async multi-AI bridge rules (keyword-triggered only)
globs: 
alwaysApply: true
---

Follow `{{BASE_DIR}}\GLOBAL_AGENTS.md`:

{{CORE_RULES}}

### Cursor notes
- Daily coding: do not auto-submit reviews.
- On 「請互審」: prefer `submit_review` reviewers=["claude"] or ["chatgpt"], then `get_job`.
- On 「檢查任務」: `list_jobs` and report.
'@

$cursorRule = $cursorTemplate.Replace("{{BASE_DIR}}", $baseDir).Replace("{{CORE_RULES}}", $coreRules)

$claudeTemplate = @'
# Claude Code global guidance

@{{BASE_DIR}}\GLOBAL_AGENTS.md

### Claude notes
- Daily work: no auto peer review.
- On 「請互審」: `submit_review` with chatgpt or agy; poll `get_job`; fix only if findings are valid (max 2 rounds).
- On 「檢查任務」: `list_jobs`.
'@

$claudeRule = $claudeTemplate.Replace("{{BASE_DIR}}", $baseDir)

[System.IO.File]::WriteAllText((Join-Path $baseDir "GLOBAL_AGENTS.md"), $coreRules, $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $env:USERPROFILE ".cursor\rules\ai-bridge.mdc"), $cursorRule, $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $env:USERPROFILE ".claude\CLAUDE.md"), $claudeRule, $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $env:USERPROFILE ".codex\AGENTS.md"), $coreRules, $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $env:USERPROFILE ".gemini\GEMINI.md"), $coreRules, $utf8NoBom)

Write-Host "[OK] ai-bridge v5 global rules deployed." -ForegroundColor Green
