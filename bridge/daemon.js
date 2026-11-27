import {
  ensureDirs,
  claimNextJob,
  updateJob,
  aggregateCompletedReviews,
  acquireExecLock,
  releaseExecLock,
  dispatchToRole,
  sendToast,
  JOBS_DIR
} from "./runner.js";

const POLL_INTERVAL_MS = 2000;
let isBusy = false;

async function executeClaimedJob(job) {
  console.log(`[${new Date().toISOString()}] Running ${job.id} -> ${job.target} (${job.type})`);

  await acquireExecLock();
  try {
    const res = await dispatchToRole(job.target, job.prompt, job);
    const output = (res.stdout || res.stderr || "(no output)").trim();
    let result = output;
    if (job.type === "review") {
      try {
        result = JSON.parse(output);
      } catch {
        // Keep raw text if model did not return JSON
        result = { raw: output, parseError: true };
      }
    }

    await updateJob(job.id, {
      status: "completed",
      result,
      error: res.status !== 0 ? `exit=${res.status}` : "",
      finishedAt: new Date().toISOString()
    });
    sendToast("ai-bridge job done", `${job.target} completed ${job.id}`);
    console.log(`[${new Date().toISOString()}] Completed ${job.id} (exit=${res.status})`);
  } catch (err) {
    const timedOut = err.code === "TIMEOUT" || /timed out/i.test(err.message || "");
    await updateJob(job.id, {
      status: timedOut ? "timeout" : "failed",
      error: err.message || String(err),
      finishedAt: new Date().toISOString()
    });
    sendToast("ai-bridge job failed", `${job.target}: ${err.message}`);
    console.error(`[${new Date().toISOString()}] Failed ${job.id}:`, err.message);
  } finally {
    releaseExecLock();
  }
}

async function poll() {
  if (isBusy) return;
  isBusy = true;
  try {
    const aggregated = await aggregateCompletedReviews();
    for (const parent of aggregated) {
      sendToast("ai-bridge review ready", `Review ${parent.id} finished`);
      console.log(`[${new Date().toISOString()}] Aggregated review ${parent.id}`);
    }

    const job = await claimNextJob();
    if (!job) return;
    await executeClaimedJob(job);
  } catch (err) {
    console.error(`[${new Date().toISOString()}] Poll error:`, err.message);
  } finally {
    isBusy = false;
  }
}

ensureDirs();
console.log(`[ai-bridge daemon v5] Orchestrator started. Jobs dir: ${JOBS_DIR}`);
console.log(`[ai-bridge daemon v5] Polling every ${POLL_INTERVAL_MS}ms (single executor).`);
setInterval(poll, POLL_INTERVAL_MS);
poll();
