import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import {
  ROLES,
  DEFAULT_BUDGET_MS,
  MAX_REVIEW_ROUNDS,
  ensureDirs,
  submitTask,
  submitReview,
  getJob,
  listJobs,
  cancelJob,
  setNotifyPaused
} from "./runner.js";

ensureDirs();

const server = new McpServer({ name: "ai-bridge", version: "5.0.0" });

function jobSummary(job) {
  if (!job) return null;
  return {
    id: job.id,
    type: job.type,
    status: job.status,
    target: job.target,
    reviewers: job.reviewers,
    childJobIds: job.childJobIds,
    parentJobId: job.parentJobId || undefined,
    budgetMs: job.budgetMs,
    round: job.round,
    maxRounds: job.maxRounds,
    depth: job.depth,
    createdAt: job.createdAt,
    startedAt: job.startedAt || undefined,
    finishedAt: job.finishedAt || undefined,
    error: job.error || undefined,
    result: job.result
  };
}

function textResult(payload, isError = false) {
  return {
    content: [{ type: "text", text: typeof payload === "string" ? payload : JSON.stringify(payload, null, 2) }],
    ...(isError ? { isError: true } : {})
  };
}

server.tool(
  "submit_task",
  "Enqueue an async task for one local AI. Returns jobId immediately (does not wait — avoids MCP host timeouts). Use get_job to poll.",
  {
    target: z.enum(ROLES).describe("Which AI worker should run the task"),
    prompt: z.string().describe("Task instructions or question"),
    workspace: z.string().optional().describe("Optional absolute project path"),
    allowWrite: z
      .boolean()
      .optional()
      .default(false)
      .describe("Allow the worker to modify files (default false)"),
    budgetMs: z
      .number()
      .optional()
      .describe(`Wall-clock budget for the worker in ms (default ${DEFAULT_BUDGET_MS})`),
    replyTo: z.enum(ROLES).optional().describe("Optional role label stored on the job for the requester")
  },
  async ({ target, prompt, workspace, allowWrite, budgetMs, replyTo }) => {
    try {
      const job = await submitTask({
        target,
        prompt,
        workspace: workspace || "",
        allowWrite: Boolean(allowWrite),
        budgetMs: budgetMs || DEFAULT_BUDGET_MS,
        depth: 0,
        replyTo: replyTo || ""
      });
      return textResult({
        ok: true,
        message: "Task queued. Poll get_job until status is completed/failed/timeout.",
        job: jobSummary(job)
      });
    } catch (err) {
      return textResult(`submit_task failed: ${err.message}`, true);
    }
  }
);

server.tool(
  "submit_review",
  "Enqueue async peer review(s). Creates a parent job + one child per reviewer. Returns immediately with job ids. Reviewers are read-only and cannot re-delegate.",
  {
    prompt: z
      .string()
      .describe("What to review: include paths, diff summary, or acceptance criteria"),
    reviewers: z
      .array(z.enum(ROLES))
      .min(1)
      .describe("One or more reviewers, e.g. ['claude','chatgpt']"),
    workspace: z.string().optional().describe("Optional absolute project path"),
    budgetMs: z
      .number()
      .optional()
      .describe(`Per-reviewer wall-clock budget in ms (default ${DEFAULT_BUDGET_MS})`),
    maxRounds: z
      .number()
      .optional()
      .describe(`Advisory max fix rounds for the lead AI (capped at ${MAX_REVIEW_ROUNDS})`),
    artifactRef: z.string().optional().describe("Optional label/path for the artifact under review")
  },
  async ({ prompt, reviewers, workspace, budgetMs, maxRounds, artifactRef }) => {
    try {
      const { parent, children } = await submitReview({
        prompt,
        reviewers,
        workspace: workspace || "",
        budgetMs: budgetMs || DEFAULT_BUDGET_MS,
        maxRounds: maxRounds || MAX_REVIEW_ROUNDS,
        artifactRef: artifactRef || "",
        depth: 0,
        round: 0
      });
      return textResult({
        ok: true,
        message:
          "Review queued. Poll get_job(parent.id). Parent completes when all child reviewers finish.",
        parent: jobSummary(parent),
        children: children.map(jobSummary)
      });
    } catch (err) {
      return textResult(`submit_review failed: ${err.message}`, true);
    }
  }
);

server.tool(
  "get_job",
  "Fetch status and result for a job id returned by submit_task or submit_review",
  {
    jobId: z.string().describe("Job id, e.g. job_... or rev_...")
  },
  async ({ jobId }) => {
    try {
      const job = await getJob(jobId);
      if (!job) return textResult(`Job not found: ${jobId}`, true);
      return textResult({ ok: true, job: jobSummary(job) });
    } catch (err) {
      return textResult(`get_job failed: ${err.message}`, true);
    }
  }
);

server.tool(
  "list_jobs",
  "List recent jobs (newest first)",
  {
    status: z
      .enum(["pending", "running", "completed", "failed", "timeout", "cancelled"])
      .optional()
      .describe("Optional status filter"),
    limit: z.number().optional().default(20).describe("Max jobs to return (1-100)")
  },
  async ({ status, limit }) => {
    try {
      const jobs = await listJobs({ status, limit: limit || 20 });
      return textResult({ ok: true, count: jobs.length, jobs: jobs.map(jobSummary) });
    } catch (err) {
      return textResult(`list_jobs failed: ${err.message}`, true);
    }
  }
);

server.tool(
  "cancel_job",
  "Cancel a pending job (running jobs are not force-killed mid-flight in v5)",
  {
    jobId: z.string().describe("Job id to cancel")
  },
  async ({ jobId }) => {
    try {
      const job = await cancelJob(jobId);
      if (!job) return textResult(`Job not found: ${jobId}`, true);
      return textResult({
        ok: true,
        job: jobSummary(job),
        message:
          job.status === "cancelled"
            ? "Job cancelled."
            : `Job status is ${job.status}; only pending jobs can be cancelled.`
      });
    } catch (err) {
      return textResult(`cancel_job failed: ${err.message}`, true);
    }
  }
);

server.tool(
  "set_notification",
  "Pause or resume desktop/console notifications when jobs finish",
  {
    paused: z.boolean().describe("true = pause notifications, false = resume")
  },
  async ({ paused }) => {
    const state = setNotifyPaused(paused);
    return textResult({
      ok: true,
      paused: state.paused,
      message: state.paused ? "Notifications paused." : "Notifications resumed."
    });
  }
);

const transport = new StdioServerTransport();
await server.connect(transport);
