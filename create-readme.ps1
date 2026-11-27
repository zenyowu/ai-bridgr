$utf8NoBom = New-Object System.Text.UTF8Encoding $false
$readmePath = "$env:USERPROFILE\ai-bridge\README.md"

$readmeContent = @'
# ai-bridge v4.0 四方協作與遠端操作速查手冊

本機四方橋接架構串聯 **Cursor**、**Antigravity (`agy`)**、**ChatGPT (`codex`)** 與 **Claude Code (`claude`)**，共用訂閱額度並支援關鍵字觸發互審、背景自動輪詢回報、Windows 桌面通知與手機遠端控制。

---

## 一、 日常觸發關鍵字（已設為 Windows 全域生效）

> **預設行為**：平常寫碼或重構後，AI 會**直接完成並回報，不會主動呼叫其他 AI**；僅在收到以下關鍵字時才會發起跨 AI 協作。

| 觸發關鍵字 | 執行行為說明 | 適用場景 |
| :--- | :--- | :--- |
| **「請互審」 / 「進行互審」** | 主導 AI 呼叫另一位適合的 AI 進行獨立 Code Review，若有合理缺陷則自動修正（最多 2 輪）並總結。 | 寫完核心業務邏輯、併發控制或 API 變更後雙重把關。 |
| **「三方會審」 / 「多方評估」** | 同時或依序呼叫其餘三位 AI 收集意見，彙整優缺點對照表與最終建議。 | 重大架構決策、疑難雜症卡關或資料庫 Schema 異動前。 |
| **「問 Claude」 / 「問 ChatGPT」 / 「問 agy」** | 精準呼叫對應的單一 AI 詢問特定問題或審查意見。 | 需要特定模型的專長視角（如架構分析或邊界條件）。 |
| **「叫 Cursor 改」** | 透過 `ask_cursor` 委派本機 Cursor Agent 直接修改指定專案目錄程式碼。 | 在終端機 `agy` / `claude` 規劃完後，交由 Cursor 落地寫碼。 |
| **「檢查任務」 / 「收信」** | 依照當前 AI 身份呼叫 `read_messages`，讀取非同步待辦規格或自動回報結果並開工。 | 跨視窗或跨階段非同步交接工作。 |
| **「暫停通知」 / 「恢復通知」** | 呼叫 `set_notification` 切換 Windows 桌面右下角 Toast 通知開關。 | 專注開發或簡報時暫時關閉彈窗提醒。 |

---

## 二、 背景輪詢器與通知控制指令

- **啟動背景自動輪詢器（每 5 秒掃描一次信箱）**：
  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Users\zenyo\ai-bridge\start-daemon.ps1
  ```
- **手動暫停 / 恢復桌面通知**：
  ```powershell
  .\pause-notify.ps1 -Pause
  .\pause-notify.ps1 -Resume
  ```

---

## 三、 手機 / 網頁遠端控制啟動指令（出門在外遙控本機）

> **前提**：Windows 電源設定建議將「接上電源時進入睡眠」設為**永不**。連上任一台本機 AI 後，皆可直接使用上方關鍵字指揮全部四個 AI。

### 1. Claude Code Remote Control（最推薦，CLI 一行啟動）
- **終端機啟動新工作階段**：
  ```powershell
  claude --rc
  ```
- **進行中的對話交接給手機**：在對話框輸入 `/rc`
- **遠端連線入口**：手機 **Claude App（Code 分頁）** 或瀏覽器開啟 `https://claude.ai`

### 2. Antigravity (`agy`) Remote Control
- **本機開啟**：Antigravity App 按 `Ctrl + ,` > **Application** > 開啟 **Enable Remote Control**
- **遠端連線入口**：手機或瀏覽器開啟 `https://google.com` 切換至本機裝置

### 3. OpenAI Codex Remote
- **本機開啟**：保持開啟 **ChatGPT 桌面版 App** > **Settings** > **Connections** > 開啟控制此電腦並用手機掃描 QR Code
- **遠端連線入口**：手機 **ChatGPT App（Remote 分頁）**

---

## 四、 核心檔案路徑與維護速查

| 用途 | 檔案路徑 |
| :--- | :--- |
| **核心執行引擎（CLI / 鎖 / 通知）** | `C:\Users\zenyo\ai-bridge\runner.js` |
| **MCP 橋接主程式（7 tools）** | `C:\Users\zenyo\ai-bridge\index.js` |
| **背景輪詢守護進程** | `C:\Users\zenyo\ai-bridge\daemon.js` |
| **非同步訊息佇列** | `C:\Users\zenyo\ai-bridge\bridge-queue.json` |
| **通知開關狀態檔** | `C:\Users\zenyo\ai-bridge\notify-state.json` |
| **安裝與四方註冊腳本** | `C:\Users\zenyo\ai-bridge\install-ai-bridge.ps1` |
| **啟動輪詢 / 通知切換腳本** | `C:\Users\zenyo\ai-bridge\start-daemon.ps1` / `pause-notify.ps1` |
| **共用全域規範母本** | `C:\Users\zenyo\ai-bridge\GLOBAL_AGENTS.md` |
| **Cursor 全域規則 / MCP** | `C:\Users\zenyo\.cursor\rules\ai-bridge.mdc` / `mcp.json` |
| **Claude Code 全域規則 / MCP** | `C:\Users\zenyo\.claude\CLAUDE.md` / `C:\Users\zenyo\.claude.json` |
| **Codex 全域規則 / MCP** | `C:\Users\zenyo\.codex\AGENTS.md` / `config.toml` |
| **Antigravity 全域規則 / MCP** | `C:\Users\zenyo\.gemini\GEMINI.md` / `config\mcp_config.json` |

---

## 五、 異常快速排查

- **檢查 MCP 連線狀態**：
  - Claude Code：`claude mcp list`（確認顯示 `✓ Connected`）
  - Codex CLI：`codex mcp list`（確認顯示 `ai-bridge`）
  - Cursor：Settings > MCP 確認 `ai-bridge` 亮綠燈且顯示 `7 tools`
- **子工具無回應或報錯**：在 PowerShell 單獨執行 `agy --version`、`agent --version`、`codex --version` 或 `claude --version` 確認登入狀態未過期。
'@

[System.IO.File]::WriteAllText($readmePath, $readmeContent, $utf8NoBom)
cursor $readmePath
