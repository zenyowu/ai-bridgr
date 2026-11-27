$ErrorActionPreference = "Stop"
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
$baseDir = "$env:USERPROFILE\ai-bridge"

$dirs = @(
  $baseDir,
  "$env:USERPROFILE\.cursor\rules",
  "$env:USERPROFILE\.claude",
  "$env:USERPROFILE\.codex",
  "$env:USERPROFILE\.gemini"
)
foreach ($d in $dirs) {
  New-Item -ItemType Directory -Force -Path $d | Out-Null
}

$coreRules = @'
# 全域多 AI 協作與開發規範 (ai-bridge 4-Way Protocol)

## 1. 語言與技術棧基礎
- **溝通與註解**：所有對話、審查意見與總結一律使用**繁體中文**；所有程式碼註解、Git Commit Message 與日誌一律使用**英文**。
- **架構環境**：前後端 Single-repo 專案優先遵循 Java / Spring Boot 3.x 微服務（Feign/RestClient、Kafka）與 React / Next.js / Zustand / Tailwind CSS / Ant Design 最佳實踐。

## 2. ai-bridge 四方協作與關鍵字觸發機制
本機已掛載 `ai-bridge` MCP Server，提供 `ask_agy`、`ask_cursor`、`ask_chatgpt`、`ask_claude` 同步呼叫工具、`post_message` / `read_messages` 非同步信箱，以及 `set_notification` 桌面通知開關。

### 核心防呆鐵則
1. **預設靜默原則（嚴禁自動互審）**：平常撰寫、修改或重構程式碼後，**直接完成並向使用者報告即可，絕對不要主動呼叫任何 `ask_*` 工具**，除非使用者明確輸入下方觸發關鍵字。
2. **被動受託原則（避免無窮迴圈）**：若輸入提示詞開頭包含 `[SYSTEM: 此請求來自 ai-bridge 同步委派...]`，代表你目前是「受託執行者或審查員」，**嚴禁再次呼叫任何 `ask_*` 工具**，請直接完成任務或給出審查意見後結束輸出。

### 關鍵字觸發指令表（僅在收到關鍵字時執行）
- **「請互審」 / 「進行互審」**：
  - 針對剛修改的程式碼或指定區塊，呼叫另一位適合的 AI（如 `ask_claude` 審查架構品質、`ask_chatgpt` 檢查邊界條件與安全漏洞、`ask_agy` 驗證前後端整合）進行獨立 Code Review。
  - 若對方提出合理缺陷，由你（主導 AI）直接修正程式碼（最多 2 輪互審修正），最後向使用者總結修正內容與審查意見。
- **「三方會審」 / 「多方評估」**：
  - 針對目前的架構設計、疑難雜症或關鍵實作，同時或依序呼叫其他三位 AI 的 `ask_*` 工具收集意見，彙整優缺點對照表與最終建議給使用者。
- **「問 Claude」 / 「問 ChatGPT」 / 「問 agy」 / 「叫 Cursor 改」**：
  - 精準呼叫對應的單一 `ask_*` 工具轉達問題或委派修改。
- **「檢查任務」 / 「收信」**：
  - 依照你目前的身份（`cursor` / `agy` / `chatgpt` / `claude`）呼叫 `read_messages`，讀取待辦規格或自動回報結果並直接動工。
- **「暫停通知」 / 「恢復通知」**：
  - 呼叫 `set_notification(paused=true)` 暫停 Windows 桌面 Toast 通知，或呼叫 `set_notification(paused=false)` 恢復通知。

## 3. 測試與品質把關
- 後端業務邏輯修改需符合 **JUnit 5 + Mockito + Testcontainers** 測試規範；前端關鍵互動與狀態需符合 **Vitest + Playwright** 規範。
'@

$cursorTemplate = @'
---
description: 全域四方 AI 協作規範（僅在收到指定關鍵字時才觸發互審）
globs: 
alwaysApply: true
---

請嚴格遵守全域規範檔案 `{{BASE_DIR}}\GLOBAL_AGENTS.md` 中的所有開發與 `ai-bridge` 協作規範：

{{CORE_RULES}}

### Cursor 專屬執行補充
- **日常寫碼不自動互審**：完成程式碼修改後直接結束並向我報告，**不要主動呼叫 `ask_*` 工具**。
- **觸發「請互審」時**：優先呼叫 `ask_claude`（架構與程式碼品質審查）或 `ask_chatgpt`（邊界條件與安全檢查），並根據合理建議自動修正後總結。
- **觸發「檢查任務」時**：立即執行 `read_messages(role="cursor")`。
'@

$cursorRule = $cursorTemplate.Replace("{{BASE_DIR}}", $baseDir).Replace("{{CORE_RULES}}", $coreRules)

$claudeTemplate = @'
# Claude Code 全域專案指引

@{{BASE_DIR}}\GLOBAL_AGENTS.md

### Claude Code 專屬執行補充
- **日常寫碼不自動互審**：完成開發或重構後直接向我報告，**不要主動呼叫 `ask_*` 工具**。
- **觸發「請互審」時**：優先呼叫 `ask_chatgpt`（設定 `allowWrite=false` 唯讀審查）或 `ask_agy` 進行第二意見確認，若有合理缺陷則修正並總結。
- **觸發「檢查任務」時**：立即執行 `read_messages(role="claude")`。
'@

$claudeRule = $claudeTemplate.Replace("{{BASE_DIR}}", $baseDir)

[System.IO.File]::WriteAllText("$baseDir\GLOBAL_AGENTS.md", $coreRules, $utf8NoBom)
[System.IO.File]::WriteAllText("$env:USERPROFILE\.cursor\rules\ai-bridge.mdc", $cursorRule, $utf8NoBom)
[System.IO.File]::WriteAllText("$env:USERPROFILE\.claude\CLAUDE.md", $claudeRule, $utf8NoBom)
[System.IO.File]::WriteAllText("$env:USERPROFILE\.codex\AGENTS.md", $coreRules, $utf8NoBom)
[System.IO.File]::WriteAllText("$env:USERPROFILE\.gemini\GEMINI.md", $coreRules, $utf8NoBom)

Write-Host "[OK] All 5 global rule files deployed successfully!" -ForegroundColor Green