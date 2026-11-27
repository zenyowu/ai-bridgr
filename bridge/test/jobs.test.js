import { describe, it, after } from "node:test";
import assert from "node:assert/strict";
import fs from "fs";
import os from "os";
import path from "path";

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "ai-bridge-test-"));
process.env.AI_BRIDGE_DIR = tmp;

const {
  JOBS_DIR,
  submitTask,
  submitReview,
  getJob,
  listJobs,
  cancelJob,
  claimNextJob,
  aggregateCompletedReviews,
  updateJob,
  MAX_DEPTH
} = await import("../runner.js");

async function clearJobs() {
  if (!fs.existsSync(JOBS_DIR)) return;
  for (const f of fs.readdirSync(JOBS_DIR)) {
    if (f.endsWith(".json")) fs.unlinkSync(path.join(JOBS_DIR, f));
  }
}

describe("ai-bridge job orchestrator", () => {
  after(() => {
    fs.rmSync(tmp, { recursive: true, force: true });
  });

  it("submit_task returns pending job immediately", async () => {
    await clearJobs();
    const job = await submitTask({
      target: "claude",
      prompt: "Review auth module",
      budgetMs: 60_000
    });
    assert.equal(job.status, "pending");
    assert.equal(job.target, "claude");
    assert.ok(job.id.startsWith("job_"));
    const loaded = await getJob(job.id);
    assert.equal(loaded.prompt, "Review auth module");
  });

  it("submit_review creates parent + children", async () => {
    await clearJobs();
    const { parent, children } = await submitReview({
      prompt: "Review PR diff",
      reviewers: ["claude", "chatgpt"],
      budgetMs: 90_000
    });
    assert.equal(parent.childJobIds.length, 2);
    assert.equal(children.length, 2);
    assert.equal(children.every((c) => c.allowWrite === false), true);
    assert.equal(children.every((c) => c.depth >= 1), true);
    assert.ok(!parent.target);
  });

  it("claimNextJob marks job running and skips parent aggregators", async () => {
    await clearJobs();
    const { parent } = await submitReview({
      prompt: "agg test",
      reviewers: ["agy"]
    });
    const claimed = await claimNextJob();
    assert.ok(claimed);
    assert.equal(claimed.status, "running");
    assert.notEqual(claimed.id, parent.id);
    assert.equal(claimed.parentJobId, parent.id);
  });

  it("cancel only affects pending jobs", async () => {
    await clearJobs();
    const job = await submitTask({ target: "cursor", prompt: "x" });
    const cancelled = await cancelJob(job.id);
    assert.equal(cancelled.status, "cancelled");
  });

  it("aggregateCompletedReviews rolls up children", async () => {
    await clearJobs();
    const { parent, children } = await submitReview({
      prompt: "rollup",
      reviewers: ["claude", "chatgpt"]
    });
    for (const child of children) {
      await updateJob(child.id, {
        status: "completed",
        result: { findings: [], summary: "ok", verdict: "approve" },
        finishedAt: new Date().toISOString()
      });
    }
    const updated = await aggregateCompletedReviews();
    const done = updated.find((j) => j.id === parent.id);
    assert.ok(done);
    assert.equal(done.status, "completed");
    assert.equal(done.result.reports.length, 2);
  });

  it("rejects depth above MAX_DEPTH", async () => {
    await clearJobs();
    await assert.rejects(
      () =>
        submitTask({
          target: "claude",
          prompt: "loop",
          depth: MAX_DEPTH + 1
        }),
      /MAX_DEPTH/
    );
  });

  it("list_jobs filters by status", async () => {
    await clearJobs();
    const a = await submitTask({ target: "claude", prompt: "keep pending" });
    const b = await submitTask({ target: "agy", prompt: "to cancel" });
    await cancelJob(b.id);
    const jobs = await listJobs({ status: "cancelled", limit: 50 });
    assert.ok(jobs.some((j) => j.id === b.id));
    assert.ok(!jobs.some((j) => j.id === a.id));
  });
});
