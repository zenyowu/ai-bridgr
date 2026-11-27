import fs from "fs";
import path from "path";
import { spawn, execSync } from "child_process";

export const USER_HOME = process.env.USERPROFILE || process.env.HOME;
export const BASE_DIR = process.env.AI_BRIDGE_DIR || path.join(USER_HOME, "ai-bridge");
export const JOBS_DIR = path.join(BASE_DIR, "jobs");
export const LOCK_FILE = path.join(BASE_DIR, "exec.lock");
export const STORE_LOCK_FILE = path.join(BASE_DIR, "store.lock");
export const NOTIFY_STATE_FILE = path.join(BASE_DIR, "notify-state.json");

export const ROLES = ["cursor", "agy", "chatgpt", "claude"];

/** Hard limits for multi-AI collaboration */
export const DEFAULT_BUDGET_MS = 180_000; // 3 minutes per worker
export const MAX_BUDGET_MS = 600_000; // 10 minutes absolute cap
export const MAX_REVIEW_ROUNDS = 2;
export const MAX_DEPTH = 1; // trustees cannot re-delegate
export const STALE_LOCK_MS = 600_000;
export const STORE_LOCK_WAIT_MS = 30_000;

const REVIEW_SYSTEM_PREFIX = `[SYSTEM: ai-bridge async review job]
Rules:
1. You are a READ-ONLY reviewer (depth already consumed). Do NOT modify files.
2. Do NOT call ask_*, submit_*, post_message, or any ai-bridge / MCP delegation tools.
3. Reply with JSON only, no markdown fences:
{"findings":[{"severity":"path","severity":"issue","severity":"low|medium|high","suggestion":"..."}],"summary":"...","verdict":"approve|revise"}
`;

const TASK_SYSTEM_PREFIX = `[SYSTEM: ai-bridge async task job]
Rules:
1. Complete the task directly. Do NOT call ask_*, submit_*, or any ai-bridge delegation tools (prevents loops).
2. When finished, output a concise English summary of what you did or concluded.
`;

export function ensureDirs() {
  for (const dir of [BASE_DIR, JOBS_DIR]) {
    if (!fs.existsSync(dir)) fs.mkdirSync(dir, { recursive: true });
  }
}

export function atomicWriteJson(filePath, data) {
  const dir = path.dirname(filePath);
  if (!fs.existsSync(dir)) fs.mkdirSync(dir, { recursive: true });
  const tmpPath = `${filePath}.${process.pid}.${Date.now()}.tmp`;
  fs.writeFileSync(tmpPath, JSON.stringify(data, null, 2), "utf-8");
  fs.renameSync(tmpPath, filePath);
}

async function acquireNamedLock(lockPath, waitTimeoutMs = STORE_LOCK_WAIT_MS) {
  const start = Date.now();
  while (true) {
    try {
      const payload = JSON.stringify({ pid: process.pid, createdAt: Date.now() });
      fs.writeFileSync(lockPath, payload, { flag: "wx", encoding: "utf-8" });
      return true;
    } catch (err) {
      if (err.code !== "EEXIST") throw err;
      try {
        const stat = fs.statSync(lockPath);
        if (Date.now() - stat.mtimeMs > STALE_LOCK_MS) {
          fs.unlinkSync(lockPath);
          continue;
        }
      } catch {
        continue;
      }
      if (Date.now() - start > waitTimeoutMs) {
        throw new Error(`Timed out waiting for lock: ${path.basename(lockPath)}`);
      }
      await new Promise((r) => setTimeout(r, 50));
    }
  }
}

function releaseNamedLock(lockPath) {
  try {
    if (fs.existsSync(lockPath)) fs.unlinkSync(lockPath);
  } catch {
    // ignore
  }
}

export async function withStoreLock(fn) {
  ensureDirs();
  await acquireNamedLock(STORE_LOCK_FILE);
  try {
    return await fn();
  } finally {
    releaseNamedLock(STORE_LOCK_FILE);
  }
}

export async function acquireExecLock(waitTimeoutMs = 120_000) {
  ensureDirs();
  return acquireNamedLock(LOCK_FILE, waitTimeoutMs);
}

export function releaseExecLock() {
  releaseNamedLock(LOCK_FILE);
}

function jobPath(id) {
  return path.join(JOBS_DIR, `${id}.json`);
}

export function newJobId(prefix = "job") {
  return `${prefix}_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
}

function clampBudget(ms) {
  const n = Number(ms);
  if (!Number.isFinite(n) || n <= 0) return DEFAULT_BUDGET_MS;
  return Math.min(Math.floor(n), MAX_BUDGET_MS);
}

export function createJobRecord(input) {
  const now = new Date().toISOString();
  return {
    id: input.id || newJobId(input.type === "review" ? "rev" : "job"),
    type: input.type || "task",
    status: "pending",
    target: input.target || null,
    prompt: input.prompt || "",
    workspace: input.workspace || "",
    allowWrite: Boolean(input.allowWrite),
    depth: Number.isFinite(input.depth) ? input.depth : 0,
    round: Number.isFinite(input.round) ? input.round : 0,
    maxRounds: Math.min(
      Number.isFinite(input.maxRounds) ? input.maxRounds : MAX_REVIEW_ROUNDS,
      MAX_REVIEW_ROUNDS
    ),
    budgetMs: clampBudget(input.budgetMs),
    parentJobId: input.parentJobId || "",
    childJobIds: Array.isArray(input.childJobIds) ? input.childJobIds : [],
    reviewers: Array.isArray(input.reviewers) ? input.reviewers : [],
    replyTo: input.replyTo || "",
    artifactRef: input.artifactRef || "",
    result: null,
    error: "",
    createdAt: now,
    updatedAt: now,
    startedAt: "",
    finishedAt: ""
  };
}

export async function saveJob(job) {
  return withStoreLock(() => {
    job.updatedAt = new Date().toISOString();
    atomicWriteJson(jobPath(job.id), job);
    return job;
  });
}

export async function createJob(input) {
  const job = createJobRecord(input);
  if (job.depth > MAX_DEPTH) {
    throw new Error(`Job depth ${job.depth} exceeds MAX_DEPTH=${MAX_DEPTH}; trustees cannot re-delegate.`);
  }
  return saveJob(job);
}

export function readJobSync(id) {
  const file = jobPath(id);
  if (!fs.existsSync(file)) return null;
  try {
    return JSON.parse(fs.readFileSync(file, "utf-8"));
  } catch {
    return null;
  }
}

export async function getJob(id) {
  return withStoreLock(() => readJobSync(id));
}

export async function updateJob(id, patch) {
  return withStoreLock(() => {
    const job = readJobSync(id);
    if (!job) return null;
    Object.assign(job, patch, { updatedAt: new Date().toISOString() });
    atomicWriteJson(jobPath(id), job);
    return job;
  });
}

export async function listJobs({ status, limit = 20 } = {}) {
  return withStoreLock(() => {
    ensureDirs();
    const files = fs.readdirSync(JOBS_DIR).filter((f) => f.endsWith(".json"));
    const jobs = [];
    for (const f of files) {
      try {
        const job = JSON.parse(fs.readFileSync(path.join(JOBS_DIR, f), "utf-8"));
        if (status && job.status !== status) continue;
        jobs.push(job);
      } catch {
        // skip corrupt
      }
    }
    jobs.sort((a, b) => String(b.createdAt).localeCompare(String(a.createdAt)));
    return jobs.slice(0, Math.max(1, Math.min(limit, 100)));
  });
}

export async function cancelJob(id) {
  return withStoreLock(() => {
    const job = readJobSync(id);
    if (!job) return null;
    if (job.status === "pending") {
      job.status = "cancelled";
      job.finishedAt = new Date().toISOString();
      job.updatedAt = job.finishedAt;
      atomicWriteJson(jobPath(id), job);
    }
    return job;
  });
}

/** Claim next runnable child/task job (not parent aggregators). */
export async function claimNextJob() {
  return withStoreLock(() => {
    ensureDirs();
    const files = fs.readdirSync(JOBS_DIR).filter((f) => f.endsWith(".json"));
    const pending = [];
    for (const f of files) {
      try {
        const job = JSON.parse(fs.readFileSync(path.join(JOBS_DIR, f), "utf-8"));
        if (job.status !== "pending") continue;
        // Parent review aggregators wait for children; they are not executed by CLI.
        if (job.type === "review" && job.childJobIds?.length && !job.target) continue;
        if (!job.target || !ROLES.includes(job.target)) continue;
        pending.push(job);
      } catch {
        // skip
      }
    }
    pending.sort((a, b) => String(a.createdAt).localeCompare(String(b.createdAt)));
    const job = pending[0];
    if (!job) return null;
    job.status = "running";
    job.startedAt = new Date().toISOString();
    job.updatedAt = job.startedAt;
    atomicWriteJson(jobPath(job.id), job);
    return job;
  });
}

export async function submitTask({
  target,
  prompt,
  workspace = "",
  allowWrite = false,
  budgetMs = DEFAULT_BUDGET_MS,
  depth = 0,
  replyTo = "",
  round = 0
}) {
  if (!ROLES.includes(target)) throw new Error(`Invalid target: ${target}`);
  if (!prompt || !String(prompt).trim()) throw new Error("prompt is required");
  return createJob({
    type: "task",
    target,
    prompt: String(prompt),
    workspace,
    allowWrite: Boolean(allowWrite),
    budgetMs,
    depth,
    replyTo,
    round
  });
}

/**
 * Create a parent review job + one child job per reviewer.
 * Parent completes when all children finish (daemon aggregates).
 */
export async function submitReview({
  prompt,
  reviewers,
  workspace = "",
  budgetMs = DEFAULT_BUDGET_MS,
  maxRounds = MAX_REVIEW_ROUNDS,
  artifactRef = "",
  depth = 0,
  round = 0
}) {
  if (!prompt || !String(prompt).trim()) throw new Error("prompt is required");
  const list = [...new Set((reviewers || []).filter((r) => ROLES.includes(r)))];
  if (!list.length) throw new Error("At least one valid reviewer is required");
  if (depth > MAX_DEPTH) {
    throw new Error(`Review depth ${depth} exceeds MAX_DEPTH=${MAX_DEPTH}`);
  }

  return withStoreLock(() => {
    ensureDirs();
    const parentId = newJobId("rev");
    const childIds = [];
    const children = [];

    for (const target of list) {
      const child = createJobRecord({
        id: newJobId("revc"),
        type: "review",
        target,
        prompt: String(prompt),
        workspace,
        allowWrite: false,
        budgetMs,
        depth: Math.max(depth, 1), // trustees are always depth>=1
        round,
        maxRounds,
        parentJobId: parentId,
        artifactRef
      });
      childIds.push(child.id);
      children.push(child);
      atomicWriteJson(jobPath(child.id), child);
    }

    const parent = createJobRecord({
      id: parentId,
      type: "review",
      target: null,
      prompt: String(prompt),
      workspace,
      allowWrite: false,
      budgetMs,
      depth,
      round,
      maxRounds,
      childJobIds: childIds,
      reviewers: list,
      artifactRef
    });
    atomicWriteJson(jobPath(parent.id), parent);
    return { parent, children };
  });
}

/** Re-check parent review jobs whose children all finished. */
export async function aggregateCompletedReviews() {
  return withStoreLock(() => {
    ensureDirs();
    const files = fs.readdirSync(JOBS_DIR).filter((f) => f.endsWith(".json"));
    const updated = [];
    for (const f of files) {
      let parent;
      try {
        parent = JSON.parse(fs.readFileSync(path.join(JOBS_DIR, f), "utf-8"));
      } catch {
        continue;
      }
      if (parent.type !== "review" || parent.target) continue;
      if (!["pending", "running"].includes(parent.status)) continue;
      if (!parent.childJobIds?.length) continue;

      const children = parent.childJobIds.map((id) => readJobSync(id)).filter(Boolean);
      if (children.length !== parent.childJobIds.length) continue;
      if (!children.every((c) => ["completed", "failed", "timeout", "cancelled"].includes(c.status))) {
        continue;
      }

      const reports = children.map((c) => ({
        reviewer: c.target,
        status: c.status,
        result: c.result,
        error: c.error || ""
      }));
      parent.status = children.some((c) => c.status === "completed") ? "completed" : "failed";
      parent.result = { reports };
      parent.finishedAt = new Date().toISOString();
      parent.updatedAt = parent.finishedAt;
      if (!parent.startedAt) parent.startedAt = parent.finishedAt;
      atomicWriteJson(jobPath(parent.id), parent);
      updated.push(parent);
    }
    return updated;
  });
}

function killProcessTree(pid) {
  if (!pid) return;
  try {
    if (process.platform === "win32") {
      execSync(`taskkill /pid ${pid} /T /F`, { stdio: "ignore" });
    } else {
      process.kill(-pid, "SIGKILL");
    }
  } catch {
    try {
      process.kill(pid, "SIGKILL");
    } catch {
      // ignore
    }
  }
}

export function runCli(command, args, { input = "", cwd = USER_HOME, timeoutMs = DEFAULT_BUDGET_MS } = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, {
      cwd,
      windowsHide: true,
      stdio: ["pipe", "pipe", "pipe"],
      shell: false
    });

    let stdout = "";
    let stderr = "";
    let timedOut = false;

    const timer = setTimeout(() => {
      timedOut = true;
      killProcessTree(child.pid);
    }, timeoutMs);

    child.stdout.on("data", (chunk) => {
      stdout += chunk.toString("utf-8");
    });
    child.stderr.on("data", (chunk) => {
      stderr += chunk.toString("utf-8");
    });

    child.on("error", (err) => {
      clearTimeout(timer);
      reject(err);
    });

    child.on("close", (code) => {
      clearTimeout(timer);
      if (timedOut) {
        const err = new Error(`Worker timed out after ${Math.round(timeoutMs / 1000)}s`);
        err.code = "TIMEOUT";
        reject(err);
        return;
      }
      resolve({ status: code, stdout: stdout.trim(), stderr: stderr.trim() });
    });

    if (input) child.stdin.write(input, "utf-8");
    child.stdin.end();
  });
}

function wrapPrompt(kind, prompt) {
  const prefix = kind === "review" ? REVIEW_SYSTEM_PREFIX : TASK_SYSTEM_PREFIX;
  return `${prefix}\n\n${prompt}`;
}

export async function runAgy(prompt, { kind = "task", timeoutMs = DEFAULT_BUDGET_MS } = {}) {
  const wrapped = wrapPrompt(kind, prompt);
  if (process.platform === "win32") {
    return runCli("cmd.exe", ["/c", "agy", "--dangerously-skip-permissions"], {
      input: wrapped,
      timeoutMs
    });
  }
  return runCli("agy", ["--dangerously-skip-permissions"], { input: wrapped, timeoutMs });
}

export async function runCursor(
  prompt,
  workspace,
  { kind = "task", allowWrite = false, timeoutMs = DEFAULT_BUDGET_MS } = {}
) {
  const wrapped = wrapPrompt(kind, prompt);
  const psScriptPath = path.join(USER_HOME, "AppData", "Local", "cursor-agent", "agent.ps1");
  const readOnly = kind === "review" || !allowWrite;

  let command;
  let args;
  if (process.platform === "win32" && fs.existsSync(psScriptPath)) {
    command = "powershell.exe";
    args = [
      "-NoProfile",
      "-ExecutionPolicy",
      "Bypass",
      "-File",
      psScriptPath,
      "-p",
      "--trust",
      "--output-format",
      "text",
      readOnly ? "--mode=ask" : "--force"
    ];
  } else {
    const bin = process.platform === "win32" ? "cmd.exe" : "agent";
    if (bin === "cmd.exe") {
      command = "cmd.exe";
      args = [
        "/c",
        "agent",
        "-p",
        "--trust",
        "--output-format",
        "text",
        readOnly ? "--mode=ask" : "--force"
      ];
    } else {
      command = "agent";
      args = ["-p", "--trust", "--output-format", "text", readOnly ? "--mode=ask" : "--force"];
    }
  }
  if (workspace) args.push("--workspace", workspace);
  return runCli(command, args, { input: wrapped, cwd: workspace || USER_HOME, timeoutMs });
}

export async function runChatgpt(
  prompt,
  workspace,
  { kind = "task", allowWrite = false, timeoutMs = DEFAULT_BUDGET_MS } = {}
) {
  const wrapped = wrapPrompt(kind, prompt);
  const args =
    process.platform === "win32"
      ? [
          "/c",
          "codex",
          "exec",
          "-",
          "--skip-git-repo-check",
          "--dangerously-bypass-approvals-and-sandbox"
        ]
      : ["exec", "-", "--skip-git-repo-check", "--dangerously-bypass-approvals-and-sandbox"];

  if (kind !== "review" && allowWrite) {
    args.push("--sandbox", "workspace-write");
  }

  if (process.platform === "win32") {
    return runCli("cmd.exe", args, {
      input: wrapped,
      cwd: workspace || USER_HOME,
      timeoutMs
    });
  }
  return runCli("codex", args, { input: wrapped, cwd: workspace || USER_HOME, timeoutMs });
}

export async function runClaude(
  prompt,
  workspace,
  { kind = "task", allowWrite = false, timeoutMs = DEFAULT_BUDGET_MS } = {}
) {
  const wrapped = wrapPrompt(kind, prompt);
  // Headless must never block on permission prompts (root cause of MCP timeouts).
  const baseArgs = ["-p", "--output-format", "text", "--dangerously-skip-permissions"];
  if (kind === "review") {
    // Still skip prompts so the process can finish; prompt forbids writes.
  } else if (!allowWrite) {
    // keep skip-permissions to avoid hang; instruction says do not modify if not needed
  }

  if (process.platform === "win32") {
    return runCli("cmd.exe", ["/c", "claude", ...baseArgs], {
      input: wrapped,
      cwd: workspace || USER_HOME,
      timeoutMs
    });
  }
  return runCli("claude", baseArgs, {
    input: wrapped,
    cwd: workspace || USER_HOME,
    timeoutMs
  });
}

export async function dispatchToRole(role, prompt, job) {
  const opts = {
    kind: job.type === "review" ? "review" : "task",
    allowWrite: job.type === "review" ? false : Boolean(job.allowWrite),
    timeoutMs: clampBudget(job.budgetMs)
  };
  const workspace = job.workspace || undefined;
  switch (role) {
    case "cursor":
      return runCursor(prompt, workspace, opts);
    case "agy":
      return runAgy(prompt, opts);
    case "chatgpt":
      return runChatgpt(prompt, workspace, opts);
    case "claude":
      return runClaude(prompt, workspace, opts);
    default:
      throw new Error(`Unsupported role: ${role}`);
  }
}

export function getNotifyState() {
  try {
    if (fs.existsSync(NOTIFY_STATE_FILE)) {
      return JSON.parse(fs.readFileSync(NOTIFY_STATE_FILE, "utf-8"));
    }
  } catch {
    // fallback
  }
  return { paused: false, updatedAt: "" };
}

export function setNotifyPaused(paused) {
  const state = { paused: Boolean(paused), updatedAt: new Date().toISOString() };
  ensureDirs();
  atomicWriteJson(NOTIFY_STATE_FILE, state);
  return state;
}

export function sendToast(title, message) {
  if (getNotifyState().paused) return false;
  if (process.platform !== "win32") {
    console.log(`[notify] ${title}: ${message}`);
    return true;
  }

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
