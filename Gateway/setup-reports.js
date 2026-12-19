const alpha3Operations = new Set(["transparency", "window-animation", "taskbar-animation", "game-background-recording"]);
const alpha4Operations = new Set([
  ...alpha3Operations, "edge-startup-boost", "edge-background", "chrome-background",
  "delivery-no-peers", "startup-steam", "startup-spotify", "power-balanced", "power-saver-battery", "search-manual-hdd",
]);
const statuses = {
  applied: new Set(["verified"]),
  skipped: new Set(["ineligible", "read-failed", "changed-since-preview", "already-set"]),
  interrupted: new Set(["recover-before-retry"]),
};
const uuid = /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;

export function sanitizeSetupReport(report, revision) {
  const operations = report?.version === "0.1.0-alpha.4" ? alpha4Operations : alpha3Operations;
  if (!report || report.consent !== true || typeof report.id !== "string" || !uuid.test(report.id) ||
      typeof revision !== "string" || !/^[a-f0-9]{40}$/.test(revision) || report.revision !== revision ||
      !["0.1.0-alpha.3", "0.1.0-alpha.4"].includes(report.version) ||
      !["x64", "x86"].includes(report.arch) || report.build !== 19045 ||
      !Array.isArray(report.operations) || report.operations.length < 1 || report.operations.length > operations.size) {
    throw new Error("invalid-setup-report");
  }
  const seen = new Set();
  const entries = report.operations.map((operation) => {
    if (!operation || !operations.has(operation.id) || seen.has(operation.id) ||
        !Object.hasOwn(statuses, operation.status) || !statuses[operation.status].has(operation.code)) {
      throw new Error("invalid-setup-operation");
    }
    seen.add(operation.id);
    return { id: operation.id, status: operation.status, code: operation.code };
  });
  return {
    id: report.id, version: report.version, revision, arch: report.arch, build: report.build, operations: entries,
  };
}

export async function receiveSetupReport(request, env, { limited, readSmall, json, revisions }) {
  if (env.SETUP_REPORTS_ENABLED !== "1" || !env.SETUP_DB || !env.REPORT_LIMITER) {
    return json({ error: "setup-reporting-disabled" }, 503);
  }
  if (!(await limited(env, request, "setup-report"))) return json({ error: "rate-limit" }, 429);
  const type = (request.headers.get("content-type") || "").split(";")[0].trim().toLowerCase();
  if (type !== "application/json") return json({ error: "invalid-content-type" }, 415);
  if (Number(request.headers.get("content-length") || 0) > 16384) return json({ error: "report-too-large" }, 413);

  let report;
  try {
    const input = await readSmall(request);
    const revision = Object.hasOwn(revisions, input?.version) ? revisions[input.version] : null;
    report = sanitizeSetupReport(input, revision);
  } catch {
    return json({ error: "invalid-setup-report" }, 400);
  }
  const payload = JSON.stringify(report);
  const inserted = await env.SETUP_DB.prepare(
    "INSERT INTO setup_reports (id, payload) VALUES (?, ?) ON CONFLICT(id) DO NOTHING RETURNING id",
  ).bind(report.id, payload).first();
  if (inserted) return json({ accepted: true, id: report.id, queued: true }, 202);
  const saved = await env.SETUP_DB.prepare("SELECT payload FROM setup_reports WHERE id = ?").bind(report.id).first();
  if (!saved || saved.payload !== payload) return json({ error: "conflicting-report-id" }, 409);
  return json({ accepted: true, id: report.id, duplicate: true });
}

export async function pruneSetupReports(db) {
  await db.prepare(
    "DELETE FROM setup_reports WHERE id IN (SELECT id FROM setup_reports WHERE created_at < unixepoch() - 604800 LIMIT 50)",
  ).run();
}

export async function exportSetupReport(db, github) {
  const row = await db.prepare(
    "UPDATE setup_reports SET state = 'sending' WHERE id = (SELECT id FROM setup_reports WHERE state = 'queued' ORDER BY created_at, id LIMIT 1) RETURNING id, payload",
  ).first();
  if (!row) return;
  let issue = null;
  try {
    // Claim before sending. A timeout can mean GitHub already saved the issue.
    const payload = JSON.parse(row.payload);
    const sanitized = sanitizeSetupReport({ ...payload, consent: true }, payload.revision);
    const response = await github("/issues", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        title: "YTF Setup report " + row.id,
        body: "Автоматический обезличенный отчёт.\n\n" + JSON.stringify(sanitized, null, 2),
      }),
    });
    if (response.status === 201) {
      const data = await response.json();
      if (Number.isSafeInteger(data.number) && data.number > 0) issue = data.number;
    }
  } catch {
    // The scheduled event never retries a claimed report automatically.
  }
  await db.prepare("UPDATE setup_reports SET state = ?, issue = ? WHERE id = ? AND state = 'sending'")
    .bind(issue ? "delivered" : "review", issue, row.id).run();
}
