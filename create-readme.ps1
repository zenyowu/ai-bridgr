$utf8NoBom = New-Object System.Text.UTF8Encoding $false
$readmePath = Join-Path $env:USERPROFILE "ai-bridge\README.md"

$readmeContent = @'
# ai-bridge v5.0 — Async multi-AI review handbook

Local orchestrator bridging **Cursor**, **Antigravity (`agy`)**, **ChatGPT (`codex`)**, and **Claude Code (`claude`)**.

v5 removes long-running synchronous `ask_*` MCP calls (they timed out under host limits). Cross-AI work is **enqueue → daemon worker → poll `get_job`**.

---

## 1. Keyword triggers (global rules)

| Keyword | Behavior |
| :--- | :--- |
| **「請互審」 / 「進行互審」** | `submit_review` → poll parent job → lead AI may fix (max 2 rounds) |
| **「三方會審」 / 「多方評估」** | `submit_review` with three reviewers → comparison summary |
| **「問 Claude」 / 「問 ChatGPT」 / 「問 agy」** | `submit_task` to that target |
| **「叫 Cursor 改」** | `submit_task` target=cursor with allowWrite |
| **「檢查任務」 / 「收信」** | `list_jobs` and summarize |
| **「暫停通知」 / 「恢復通知」** | `set_notification` |

Default: finish coding without calling other AIs.

---

## 2. MCP tools

- `submit_task` / `submit_review` — return `jobId` immediately
- `get_job` / `list_jobs` / `cancel_job`
- `set_notification`

Workers are read-only for reviews, cannot re-delegate (`depth` capped), and have a wall-clock budget (default 3 minutes).

---

## 3. Daemon

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File $env:USERPROFILE\ai-bridge\start-daemon.ps1
```

```powershell
.\pause-notify.ps1 -Pause
.\pause-notify.ps1 -Resume
```

---

## 4. Paths

| Purpose | Path |
| :--- | :--- |
| MCP server | `%USERPROFILE%\ai-bridge\index.js` |
| Orchestrator | `%USERPROFILE%\ai-bridge\daemon.js` |
| Job store | `%USERPROFILE%\ai-bridge\jobs\` |
| Notify state | `%USERPROFILE%\ai-bridge\notify-state.json` |
| Global rules | `%USERPROFILE%\ai-bridge\GLOBAL_AGENTS.md` |

---

## 5. Troubleshooting

- MCP green but jobs stuck in `pending`: start the daemon.
- Job `timeout`: raise `budgetMs` on submit, or shrink the review prompt.
- Claude hung in older v4 sync asks: upgrade to v5 (headless always non-interactive).
'@

$bridgeDir = Split-Path -Parent $readmePath
if (-not (Test-Path $bridgeDir)) {
    New-Item -ItemType Directory -Force -Path $bridgeDir | Out-Null
}
[System.IO.File]::WriteAllText($readmePath, $readmeContent, $utf8NoBom)
Write-Host "Wrote $readmePath" -ForegroundColor Green
