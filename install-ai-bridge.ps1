$ErrorActionPreference = "Stop"
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
$utf8WithBom = New-Object System.Text.UTF8Encoding $true
$baseDir = "$env:USERPROFILE\ai-bridge"
$bridgeScript = "$baseDir\index.js"

Write-Host "[1/6] 正在建立 ai-bridge v4.0 專案目錄與 package.json..." -ForegroundColor Cyan
New-Item -ItemType Directory -Force -Path $baseDir | Out-Null

# 1. Generate package.json
$packageJson = @'
{
  "name": "ai-bridge",
  "version": "4.0.0",
  "type": "module",
  "description": "Local 4-way MCP bridge and async daemon for Cursor, Antigravity (agy), ChatGPT (Codex), and Claude Code",
  "scripts": {
    "start": "node index.js",
    "daemon": "node daemon.js"
  },
  "dependencies": {
    "@modelcontextprotocol/sdk": "^1.32.2",
    "zod": "^4.6.7"
  }
}
'@
[System.IO.File]::WriteAllText("$baseDir\package.json", $packageJson, $utf8NoBom)

# 2. Generate core execution engine: runner.js
Write-Host "[2/6] 正在建立核心執行引擎 runner.js..." -ForegroundColor Cyan
$runnerJs = @'
import fs from "fs";
import path from "path";
import { spawn, execSync } from "child_process";

export const USER_HOME = process.env.USERPROFILE || process.env.HOME;
export const BASE_DIR = path.join(USER_HOME, "ai-bridge");
export const QUEUE_FILE = path.join(BASE_DIR, "bridge-queue.json");
export const LOCK_FILE = path.join(BASE_DIR, "exec.lock");
export const NOTIFY_STATE_FILE = path.join(BASE_DIR, "notify-state.json");
export const ROLES = ["cursor", "agy", "chatgpt", "claude"];
export const ROLE_TO_MAILBOX = {
  cursor: "toCursor",
  agy: "toAgy",
  chatgpt: "toChatgpt",
  claude: "toClaude"
};

const STALE_LOCK_MS = 600000; // 10 minutes

// Atomic JSON write to avoid partial reads or file corruption
export function atomicWriteJson(filePath, data) {
  const dir = path.dirname(filePath);
  if (!fs.existsSync(dir)) {
    fs.mkdirSync(dir, { recursive: true });
  }
  const tmpPath = `${filePath}.${process.pid}.${Date.now()}.tmp`;
  fs.writeFileSync(tmpPath, JSON.stringify(data, null, 2), "utf-8");
  fs.renameSync(tmpPath, filePath);
}

export function loadQueue() {
  if (!fs.existsSync(QUEUE_FILE)) {
    const initData = { toCursor: [], toAgy: [], toChatgpt: [], toClaude: [] };
    atomicWriteJson(QUEUE_FILE, initData);
    return initData;
  }
  let data;
  try {
    data = JSON.parse(fs.readFileSync(QUEUE_FILE, "utf-8"));
  } catch {
    data = {};
  }
  for (const key of Object.values(ROLE_TO_MAILBOX)) {
    if (!Array.isArray(data[key])) data[key] = [];
  }
  return data;
}

// Global single execution lock with stale lock cleanup
export async function acquireLock(waitTimeoutMs = 120000) {
  const start = Date.now();
  while (true) {
    try {
      const payload = JSON.stringify({ pid: process.pid, createdAt: Date.now() });
      fs.writeFileSync(LOCK_FILE, payload, { flag: "wx", encoding: "utf-8" });
      return true;
    } catch (err) {
      if (err.code !== "EEXIST") throw err;
      try {
        const stat = fs.statSync(LOCK_FILE);
        if (Date.now() - stat.mtimeMs > STALE_LOCK_MS) {
          fs.unlinkSync(LOCK_FILE);
          continue;
        }
      } catch {
        continue;
      }
      if (Date.now() - start > waitTimeoutMs) {
        throw new Error("Timed out waiting for global execution lock (exec.lock).");
      }
      await new Promise((r) => setTimeout(r, 500));
    }
  }
}

export function releaseLock() {
  try {
    if (fs.existsSync(LOCK_FILE)) fs.unlinkSync(LOCK_FILE);
  } catch {
    // Ignore cleanup errors
  }
}

// Terminate entire Windows child process tree on timeout
function killProcessTree(pid) {
  if (!pid) return;
  try {
    execSync(`taskkill /pid ${pid} /T /F`, { stdio: "ignore" });
  } catch {
    // Ignore if process already exited
  }
}

// Async CLI runner with stdin, timeout, and process tree cleanup
export function runCli(command, args, { input = "", cwd = USER_HOME, timeoutMs = 1800000 } = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, {
      cwd,
      windowsHide: true,
      stdio: ["pipe", "pipe", "pipe"]
    });

    let stdout = "";
    let stderr = "";
    let timedOut = false;

    const timer = setTimeout(() => {
      timedOut = true;
      killProcessTree(child.pid);
    }, timeoutMs);

    child.stdout.on("data", (chunk) => { stdout += chunk.toString("utf-8"); });
    child.stderr.on("data", (chunk) => { stderr += chunk.toString("utf-8"); });

    child.on("error", (err) => {
      clearTimeout(timer);
      reject(err);
    });

    child.on("close", (code) => {
      clearTimeout(timer);
      if (timedOut) {
        reject(new Error(`執行逾時 (${timeoutMs / 1000}s)，已強制清理子行程樹。`));
        return;
      }
      resolve({ status: code, stdout: stdout.trim(), stderr: stderr.trim() });
    });

    if (input) {
      child.stdin.write(input, "utf-8");
    }
    child.stdin.end();
  });
}

// 1. Run local agy (Gemini)
// Headless bridge calls cannot prompt for MCP approval; skip permission prompts so
// post_message / read_messages work after install-time allowlist is also applied.
export async function runAgy(prompt) {
  const wrappedPrompt = `[SYSTEM: 此請求來自 ai-bridge 同步委派，請直接回答或提供審查意見，勿再呼叫其他 ask_* 工具避免無窮迴圈]\n\n${prompt}`;
  const res = await runCli("cmd.exe", ["/c", "agy", "--dangerously-skip-permissions"], {
    input: wrappedPrompt,
    cwd: USER_HOME,
    timeoutMs: 1800000
  });
  return res;
}

// 2. Run local Cursor Agent (Windows PowerShell Bypass enhanced)
export async function runCursor(prompt, workspace, readOnly = false) {
  const psScriptPath = path.join(USER_HOME, "AppData", "Local", "cursor-agent", "agent.ps1");
  const hasPsScript = fs.existsSync(psScriptPath);
  const wrappedPrompt = `[SYSTEM: 此請求來自 ai-bridge 同步委派，完成任務後請直接輸出修改摘要，勿再呼叫其他 ask_* 工具避免無窮迴圈]\n\n${prompt}`;

  let command, args;
  if (hasPsScript) {
    command = "powershell.exe";
    args = [
      "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", psScriptPath,
      "-p", "--trust", "--output-format", "text",
      readOnly ? "--mode=ask" : "--force"
    ];
  } else {
    command = "cmd.exe";
    args = [
      "/c", "agent",
      "-p", "--trust", "--output-format", "text",
      readOnly ? "--mode=ask" : "--force"
    ];
  }
  if (workspace) args.push("--workspace", workspace);

  return runCli(command, args, {
    input: wrappedPrompt,
    cwd: workspace || USER_HOME,
    timeoutMs: 1800000
  });
}

// 3. Run local ChatGPT (Codex CLI)
// codex exec defaults to approval_policy=never and cannot prompt; unapproved MCP
// tools (post_message) fail. Bypass is required for headless mailbox replies.
export async function runChatgpt(prompt, workspace, allowWrite = false) {
  const args = [
    "/c", "codex", "exec", "-",
    "--skip-git-repo-check",
    "--dangerously-bypass-approvals-and-sandbox"
  ];
  if (allowWrite) {
    args.push("--sandbox", "workspace-write");
  }
  const wrappedPrompt = `[SYSTEM: 此請求來自 ai-bridge 同步委派，請直接回答或完成任務，勿再呼叫其他 ask_* 工具避免無窮迴圈]\n\n${prompt}`;

  return runCli("cmd.exe", args, {
    input: wrappedPrompt,
    cwd: workspace || USER_HOME,
    timeoutMs: 1800000
  });
}

// 4. Run local Claude Code
// Mailbox MCP tools are allowlisted in install step 6b (~/.claude/settings.json).
// allowWrite=true keeps full bypass for unattended edits.
export async function runClaude(prompt, workspace, allowWrite = false) {
  const args = ["/c", "claude", "-p", "--output-format", "text"];
  if (allowWrite) {
    args.push("--dangerously-skip-permissions");
  }
  const wrappedPrompt = `[SYSTEM: 此請求來自 ai-bridge 同步委派，請直接回答或完成任務，勿再呼叫其他 ask_* 工具避免無窮迴圈]\n\n${prompt}`;

  return runCli("cmd.exe", args, {
    input: wrappedPrompt,
    cwd: workspace || USER_HOME,
    timeoutMs: 1800000
  });
}

// Post message to async queue (type: "task" | "report")
export function postMessage(target, message, replyTo = "", type = "task") {
  const mailbox = ROLE_TO_MAILBOX[target];
  if (!mailbox) throw new Error(`無效的目標角色: ${target}`);

  const data = loadQueue();
  const entry = {
    id: `msg_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`,
    type: type === "report" ? "report" : "task",
    time: new Date().toISOString(),
    message,
    replyTo: replyTo && ROLE_TO_MAILBOX[replyTo] ? replyTo : ""
  };
  data[mailbox].push(entry);
  atomicWriteJson(QUEUE_FILE, data);
  return entry;
}

// Read and clear all messages for a role
export function readMessages(role) {
  const mailbox = ROLE_TO_MAILBOX[role];
  if (!mailbox) throw new Error(`無效的角色: ${role}`);

  const data = loadQueue();
  const msgs = data[mailbox];
  data[mailbox] = [];
  atomicWriteJson(QUEUE_FILE, data);
  return msgs;
}

// Notification state management
export function getNotifyState() {
  try {
    if (fs.existsSync(NOTIFY_STATE_FILE)) {
      return JSON.parse(fs.readFileSync(NOTIFY_STATE_FILE, "utf-8"));
    }
  } catch {
    // Fallback to default
  }
  return { paused: false, updatedAt: "" };
}

export function setNotifyPaused(paused) {
  const state = { paused: Boolean(paused), updatedAt: new Date().toISOString() };
  atomicWriteJson(NOTIFY_STATE_FILE, state);
  return state;
}

// Send Windows Toast notification unless paused
export function sendToast(title, message) {
  if (getNotifyState().paused) return false;

  const esc = (s) =>
    String(s || "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;")
      .replace(/'/g, "&apos;")
      .slice(0, 180);

  const psScript = `
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
$xml.LoadXml('<toast><visual><binding template="ToastText02"><text id="1">${esc(title)}</text><text id="2">${esc(message)}</text></binding></visual></toast>')
$toast = New-Object Windows.UI.Notifications.ToastNotification $xml
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier("ai-bridge").Show($toast)
`;
  try {
    const child = spawn(
      "powershell.exe",
      ["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", psScript],
      { windowsHide: true, stdio: "ignore", detached: true }
    );
    child.unref();
    return true;
  } catch {
    return false;
  }
}
'@
[System.IO.File]::WriteAllText("$baseDir\runner.js", $runnerJs, $utf8NoBom)

# 3. Generate MCP Server: index.js (7 tools)
Write-Host "[3/6] 正在建立 MCP Server 主程式 index.js（7 個工具）..." -ForegroundColor Cyan
$indexJs = @'
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import {
  ROLES,
  runAgy,
  runCursor,
  runChatgpt,
  runClaude,
  postMessage,
  readMessages,
  setNotifyPaused
} from "./runner.js";

const server = new McpServer({ name: "ai-bridge", version: "4.0.0" });

// 1. Sync call: ask_agy
server.tool(
  "ask_agy",
  "直接向本地的 agy (Gemini) 發送問題或請求 Code Review，並同步等待回覆",
  { prompt: z.string().describe("要傳給 agy 的程式碼、架構問題或審查指令") },
  async ({ prompt }) => {
    try {
      const res = await runAgy(prompt);
      const output = (res.stdout || res.stderr || "").trim();
      return { content: [{ type: "text", text: `【agy (Gemini) 回覆】：\n${output}` }] };
    } catch (err) {
      return { content: [{ type: "text", text: `呼叫 agy 失敗: ${err.message}` }], isError: true };
    }
  }
);

// 2. Sync call: ask_cursor
server.tool(
  "ask_cursor",
  "直接向本地的 Cursor Agent 發送指令（可修改程式碼或唯讀問答），並同步等待執行結果",
  {
    prompt: z.string().describe("要給 Cursor 的開發任務、重構指令或程式碼問題"),
    workspace: z.string().optional().describe("專案根目錄絕對路徑（例如 C:\\projects\\my-app）"),
    readOnly: z.boolean().optional().default(false).describe("true 為唯讀問答（--mode=ask），false 為允許直接修改檔案（--force）")
  },
  async ({ prompt, workspace, readOnly }) => {
    try {
      const res = await runCursor(prompt, workspace, readOnly);
      if (res.status !== 0) {
        return {
          content: [{ type: "text", text: `⚠️ Cursor CLI 異常 (Exit ${res.status}):\n${res.stderr}\n${res.stdout}` }],
          isError: true
        };
      }
      const output = (res.stdout || res.stderr || "").trim();
      return { content: [{ type: "text", text: `【Cursor Agent 回覆】：\n${output}` }] };
    } catch (err) {
      return { content: [{ type: "text", text: `呼叫 Cursor 失敗: ${err.message}` }], isError: true };
    }
  }
);

// 3. Sync call: ask_chatgpt
server.tool(
  "ask_chatgpt",
  "直接向本地的 ChatGPT (Codex CLI) 發送問題、請求第二意見審查或執行程式碼任務",
  {
    prompt: z.string().describe("要傳給 ChatGPT 的問題、程式碼片段或審查要求"),
    workspace: z.string().optional().describe("專案根目錄絕對路徑（選填）"),
    allowWrite: z.boolean().optional().default(false).describe("false 為安全唯讀審查（預設），true 允許直接修改工作區檔案")
  },
  async ({ prompt, workspace, allowWrite }) => {
    try {
      const res = await runChatgpt(prompt, workspace, allowWrite);
      if (res.status !== 0 && !res.stdout) {
        return {
          content: [{ type: "text", text: `⚠️ Codex CLI 異常 (Exit ${res.status}):\n${res.stderr}` }],
          isError: true
        };
      }
      const output = (res.stdout || res.stderr || "").trim();
      return { content: [{ type: "text", text: `【ChatGPT (Codex) 回覆】：\n${output}` }] };
    } catch (err) {
      return { content: [{ type: "text", text: `呼叫 ChatGPT 失敗: ${err.message}` }], isError: true };
    }
  }
);

// 4. Sync call: ask_claude
server.tool(
  "ask_claude",
  "直接向本地的 Claude Code 發送架構設計、深度審查或程式碼修改指令，並同步等待回覆",
  {
    prompt: z.string().describe("要傳給 Claude Code 的問題、重構需求或審查要求"),
    workspace: z.string().optional().describe("專案根目錄絕對路徑（例如 C:\\projects\\my-app）"),
    allowWrite: z.boolean().optional().default(false).describe("false 為唯讀問答與審查（預設），true 允許無頭自動修改檔案")
  },
  async ({ prompt, workspace, allowWrite }) => {
    try {
      const res = await runClaude(prompt, workspace, allowWrite);
      if (res.status !== 0 && !res.stdout) {
        return {
          content: [{ type: "text", text: `⚠️ Claude Code 異常 (Exit ${res.status}):\n${res.stderr}` }],
          isError: true
        };
      }
      const output = (res.stdout || res.stderr || "").trim();
      return { content: [{ type: "text", text: `【Claude Code 回覆】：\n${output}` }] };
    } catch (err) {
      return { content: [{ type: "text", text: `呼叫 Claude Code 失敗: ${err.message}` }], isError: true };
    }
  }
);

// 5. Async mailbox: post_message (type: "task", optional replyTo)
server.tool(
  "post_message",
  "發送非同步任務規格給另一個 AI（可指定 replyTo 讓背景守護進程執行完後自動回報）",
  {
    target: z.enum(ROLES).describe("接收任務的目標 AI"),
    message: z.string().describe("要傳遞的規格、任務指令或修改要求"),
    replyTo: z.enum(ROLES).optional().describe("選填：任務執行完成後要自動回報結果的目標 AI 信箱")
  },
  async ({ target, message, replyTo }) => {
    const entry = postMessage(target, message, replyTo || "", "task");
    const replyNote = replyTo ? `（完成後將自動回報至 ${replyTo}）` : "";
    return {
      content: [{ type: "text", text: `✅ 已將任務 ${entry.id} 寫入 ${target} 的本地收件匣${replyNote}。` }]
    };
  }
);

// 6. Async mailbox: read_messages
server.tool(
  "read_messages",
  "讀取其他 AI 傳給自己的待辦指令或自動回報結果 (role 填 'cursor'、'agy'、'chatgpt' 或 'claude')",
  {
    role: z.enum(ROLES).describe("目前正在讀取訊息的 AI 身份")
  },
  async ({ role }) => {
    const msgs = readMessages(role);
    return {
      content: [{
        type: "text",
        text: msgs.length ? JSON.stringify(msgs, null, 2) : "📭 目前收件匣沒有新訊息。"
      }]
    };
  }
);

// 7. Notification control: set_notification
server.tool(
  "set_notification",
  "暫停或恢復 ai-bridge 背景任務完成時的 Windows 桌面右下角 Toast 通知",
  {
    paused: z.boolean().describe("true 為暫停通知，false 為恢復通知")
  },
  async ({ paused }) => {
    const state = setNotifyPaused(paused);
    const statusText = state.paused ? "已暫停" : "已恢復";
    return {
      content: [{ type: "text", text: `🔔 ai-bridge Windows 桌面通知目前狀態：${statusText}。` }]
    };
  }
);

const transport = new StdioServerTransport();
await server.connect(transport);
'@
[System.IO.File]::WriteAllText($bridgeScript, $indexJs, $utf8NoBom)

# 4. Generate background polling daemon: daemon.js
Write-Host "[4/6] 正在建立背景輪詢器 daemon.js 與控制腳本..." -ForegroundColor Cyan
$daemonJs = @'
import {
  QUEUE_FILE,
  ROLE_TO_MAILBOX,
  loadQueue,
  atomicWriteJson,
  acquireLock,
  releaseLock,
  runAgy,
  runCursor,
  runChatgpt,
  runClaude,
  postMessage,
  sendToast
} from "./runner.js";

const POLL_INTERVAL_MS = 5000;
let isBusy = false;

// Pop one pending "task" message; never execute "report" messages to prevent ping-pong loops
function popNextTask() {
  const data = loadQueue();
  for (const [role, mailbox] of Object.entries(ROLE_TO_MAILBOX)) {
    const list = data[mailbox];
    const idx = list.findIndex((item) => item && item.type === "task");
    if (idx !== -1) {
      const [task] = list.splice(idx, 1);
      atomicWriteJson(QUEUE_FILE, data);
      return { role, task };
    }
  }
  return null;
}

async function dispatchToRole(role, prompt) {
  switch (role) {
    case "cursor": return runCursor(prompt, undefined, false);
    case "agy": return runAgy(prompt);
    case "chatgpt": return runChatgpt(prompt, undefined, false);
    case "claude": return runClaude(prompt, undefined, false);
    default: throw new Error(`Unsupported role: ${role}`);
  }
}

async function poll() {
  if (isBusy) return;
  isBusy = true;

  try {
    const next = popNextTask();
    if (!next) return;

    const { role, task } = next;
    console.log(`[${new Date().toISOString()}] Executing task ${task.id} -> ${role}`);

    await acquireLock();
    try {
      const res = await dispatchToRole(role, task.message);
      const output = (res.stdout || res.stderr || "(無輸出)").trim();
      console.log(`[${new Date().toISOString()}] Task ${task.id} completed (exit=${res.status})`);

      if (task.replyTo) {
        const reportText = `[ai-bridge 自動回報 | 來源: ${role} | 任務: ${task.id}]\n\n${output}`;
        postMessage(task.replyTo, reportText, "", "report");
      }

      sendToast("ai-bridge 任務完成", `${role} 已完成任務 (${task.id})`);
    } catch (err) {
      console.error(`[${new Date().toISOString()}] Task ${task.id} failed:`, err.message);

      if (task.replyTo) {
        const errText = `[ai-bridge 執行失敗回報 | 來源: ${role} | 任務: ${task.id}]\n\n${err.message}`;
        postMessage(task.replyTo, errText, "", "report");
      }

      sendToast("ai-bridge 任務失敗", `${role} 執行失敗：${err.message}`);
    } finally {
      releaseLock();
    }
  } catch (err) {
    console.error(`[${new Date().toISOString()}] Poll error:`, err.message);
  } finally {
    isBusy = false;
  }
}

console.log(`[ai-bridge daemon] Started. Polling ${QUEUE_FILE} every ${POLL_INTERVAL_MS}ms...`);
loadQueue();
setInterval(poll, POLL_INTERVAL_MS);
'@
[System.IO.File]::WriteAllText("$baseDir\daemon.js", $daemonJs, $utf8NoBom)

# Helper script: start-daemon.ps1 (UTF-8 with BOM)
$startDaemonPs1 = @'
$ErrorActionPreference = "Stop"
$daemonPath = "$env:USERPROFILE\ai-bridge\daemon.js"

Write-Host "正在啟動 ai-bridge 背景輪詢器..." -ForegroundColor Cyan
Start-Process -FilePath "node" -ArgumentList "`"$daemonPath`"" -WindowStyle Minimized
Write-Host "✅ ai-bridge daemon 已在最小化視窗中啟動。" -ForegroundColor Green
'@
[System.IO.File]::WriteAllText("$baseDir\start-daemon.ps1", $startDaemonPs1, $utf8WithBom)

# Helper script: pause-notify.ps1 (UTF-8 with BOM)
$pauseNotifyPs1 = @'
param(
    [switch]$Pause,
    [switch]$Resume
)

$ErrorActionPreference = "Stop"
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
$stateFile = "$env:USERPROFILE\ai-bridge\notify-state.json"

if ($Pause -and $Resume) {
    Write-Error "請擇一使用 -Pause 或 -Resume，不可同時指定。"
    exit 1
}
if (-not $Pause -and -not $Resume) {
    Write-Host "用法: .\pause-notify.ps1 -Pause | -Resume" -ForegroundColor Yellow
    exit 0
}

$state = @{
    paused    = [bool]$Pause
    updatedAt = (Get-Date).ToString("o")
} | ConvertTo-Json -Depth 3

[System.IO.File]::WriteAllText($stateFile, $state, $utf8NoBom)

if ($Pause) {
    Write-Host "🔕 ai-bridge 桌面通知已暫停。" -ForegroundColor Yellow
} else {
    Write-Host "🔔 ai-bridge 桌面通知已恢復。" -ForegroundColor Green
}
'@
[System.IO.File]::WriteAllText("$baseDir\pause-notify.ps1", $pauseNotifyPs1, $utf8WithBom)

# 5. Install npm dependencies
Write-Host "[5/6] 正在安裝 @modelcontextprotocol/sdk 與 zod..." -ForegroundColor Cyan
Push-Location $baseDir
try {
    cmd.exe /c "npm install"
} finally {
    Pop-Location
}

# 6. Register MCP server + grant headless permissions across all 4 AI tools
Write-Host "[6/6] 正在同步註冊 MCP，並開通 headless bridge 權限..." -ForegroundColor Cyan

# Use Node for JSON read/merge/write. PowerShell ConvertTo-Json collapses
# single-element arrays (e.g. Claude hooks.UserPromptSubmit), which breaks clients.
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
    Write-Host "  -> [6a] 已更新 MCP 註冊: $FilePath" -ForegroundColor Gray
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
    Write-Host "  -> [6b] 已開通權限 allowlist: $FilePath" -ForegroundColor Gray
}

# --- 6a. Register MCP server ---
Write-Host "  [6a] Register MCP server" -ForegroundColor DarkCyan
Merge-McpJson -FilePath "$env:USERPROFILE\.cursor\mcp.json"
Merge-McpJson -FilePath "$env:USERPROFILE\.gemini\config\mcp_config.json"
# Keep legacy Gemini settings.json path in sync (and repair stale mcp-bridge path)
Merge-McpJson -FilePath "$env:USERPROFILE\.gemini\settings.json"

if (Get-Command codex -ErrorAction SilentlyContinue) {
    try { cmd.exe /c "codex mcp remove ai-bridge" 2>$null | Out-Null } catch {}
    cmd.exe /c "codex mcp add ai-bridge -- node `"$bridgeScript`""
    Write-Host "  -> [6a] 已註冊至 Codex CLI (ChatGPT)" -ForegroundColor Gray
} else {
    Write-Warning "未偵測到 codex 指令，略過 Codex CLI 註冊。"
}

if (Get-Command claude -ErrorAction SilentlyContinue) {
    try { cmd.exe /c "claude mcp remove ai-bridge -s user" 2>$null | Out-Null } catch {}
    cmd.exe /c "claude mcp add --scope user ai-bridge -- cmd /c node `"$bridgeScript`""
    Write-Host "  -> [6a] 已註冊至 Claude Code" -ForegroundColor Gray
} else {
    Write-Warning "未偵測到 claude 指令，略過 Claude Code 註冊。"
}

if (Get-Command agy -ErrorAction SilentlyContinue) {
    try {
        cmd.exe /c "agy mcp add ai-bridge -- node `"$bridgeScript`"" 2>$null | Out-Null
        Write-Host "  -> [6a] 已註冊至 agy MCP" -ForegroundColor Gray
    } catch {
        Write-Warning "agy mcp add 失敗，已依賴 mcp_config.json / settings.json。"
    }
}

# --- 6b. Grant headless mailbox permissions ---
Write-Host "  [6b] Grant headless bridge permissions" -ForegroundColor DarkCyan

# Wildcard covers mailbox tools without flattening hooks via ConvertTo-Json.
$claudeBridgeAllows = @(
    "mcp__ai-bridge__*"
)
Merge-PermissionAllowRules -FilePath "$env:USERPROFILE\.claude\settings.json" -AllowRules $claudeBridgeAllows

$agyBridgeAllows = @(
    "mcp(ai-bridge/ask_cursor)",
    "mcp(ai-bridge/ask_claude)",
    "mcp(ai-bridge/ask_chatgpt)",
    "mcp(ai-bridge/post_message)",
    "mcp(ai-bridge/read_messages)",
    "mcp(ai-bridge/set_notification)"
)
Merge-PermissionAllowRules -FilePath "$env:USERPROFILE\.gemini\antigravity-cli\settings.json" -AllowRules $agyBridgeAllows
# Some agy builds also read ~/.gemini/settings.json permissions
Merge-PermissionAllowRules -FilePath "$env:USERPROFILE\.gemini\settings.json" -AllowRules $agyBridgeAllows

Write-Host "  -> [6b] Codex：runner 已使用 --dangerously-bypass-approvals-and-sandbox（headless 無法互動核准）" -ForegroundColor Gray
Write-Host "  -> [6b] Cursor：通常不需同等 allowlist；請確認 Settings > MCP 綠燈" -ForegroundColor Gray

Write-Host "`n✅ ai-bridge v4.0 安裝、四方 MCP 註冊與 headless 權限全部完成！" -ForegroundColor Green
Write-Host "提示：若本機已有舊版 %USERPROFILE%\ai-bridge，請重新執行本腳本或以新 runner.js 覆蓋後再開一次三方會審驗證。" -ForegroundColor DarkGray