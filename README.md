# ai-bridgr (ai-bridge v5)

Windows-oriented installer for a **local async multi-AI orchestrator** connecting:

- Cursor Agent
- Antigravity (`agy` / Gemini)
- ChatGPT (`codex`)
- Claude Code (`claude`)

## Why v5

v4 exposed synchronous `ask_*` MCP tools that spawned full CLI agents and waited. MCP hosts almost always timed out before the child finished. v5 uses:

1. **MCP** — `submit_task` / `submit_review` / `get_job` / `list_jobs` / `cancel_job` / `set_notification` (fast)
2. **Job store** — `%USERPROFILE%\ai-bridge\jobs\*.json` with a store lock
3. **Single daemon** — the only process that runs CLIs, with per-job wall-clock budget
4. **Hard limits** — review depth ≤ 1 (no re-delegate), max 2 advisory fix rounds, read-only reviewers

## Install (Windows)

```powershell
git clone <this-repo>
cd ai-bridgr
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-ai-bridge.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\setup-bridge-rule.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\ai-bridge\start-daemon.ps1"
```

Requires Node.js and the CLI tools you want to bridge.

## Repo layout

| Path | Role |
| :--- | :--- |
| `bridge/` | Source copied to `%USERPROFILE%\ai-bridge` |
| `install-ai-bridge.ps1` | Install + MCP registration |
| `setup-bridge-rule.ps1` | Global keyword rules for all four AIs |
| `create-readme.ps1` | Writes the local handbook README |

## Development

```bash
cd bridge
npm install
npm test
```

Set `AI_BRIDGE_DIR` to use an alternate data directory (tests do this automatically).
