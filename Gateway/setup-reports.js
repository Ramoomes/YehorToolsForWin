const alpha3Operations = new Set(["transparency", "window-animation", "taskbar-animation", "game-background-recording"]);
const alpha4Operations = new Set([
  ...alpha3Operations, "edge-startup-boost", "edge-background", "chrome-background",
  "delivery-no-peers", "startup-steam", "startup-spotify", "power-balanced", "power-saver-battery", "search-manual-hdd",
]);
const alpha5Operations = new Set([
  ...alpha4Operations, "edge-sleeping-tabs", "edge-sleeping-tabs-5m", "chrome-memory-saver",
  "delivery-background-cap", "windows-tips", "store-news-weather-background", "defender-scheduled-low-priority",
  "ui-client-animation", "ui-tooltip-animation", "startup-discord", "startup-teams-classic", "startup-onedrive",
  "startup-epic", "startup-gog", "sysmain-manual-hdd", "task-logon-steam", "task-logon-spotify", "task-logon-epic",
  "folder-startup-steam", "folder-startup-spotify",
]);
const alpha6Operations = new Set([
  ...alpha5Operations, "edge-energy-saver", "ui-menu-animation", "ui-combo-animation", "ui-list-smooth-scroll",
  "windows-consumer-experiences", "folder-startup-epic", "power-balanced-ac",
]);
const appIds = new Set(["7zip", "sumatra", "notepadpp", "core", "firefox-esr", "libreoffice", "vlc", "windirstat", "coreinfo"]);
const appActions = new Set(["install", "launch", "session"]);
const appStatuses = new Set(["ok", "skipped", "error"]);
const appCodes = new Set([
  "already-present", "folder-exists", "verified-path", "signature-untrusted", "signature-failed", "insufficient-space", "insufficient-system-space", "download-failed", "hash-failed", "install-failed", "verify-failed",
  "process-started", "launch-failed", "not-found", "unexpected", "unsupported", "requires-admin", "prepare-failed", "restart-required",
]);
const releases = new Map([
  ["0.1.0-alpha.3", alpha3Operations], ["0.1.0-alpha.4", alpha4Operations], ["0.1.0-alpha.5", alpha5Operations], ["0.1.0-alpha.6", alpha6Operations], ["0.1.0-rc.1", alpha6Operations], ["0.1.0-rc.2", alpha6Operations],
]);
const statuses = {
  applied: new Set(["verified"]),
  skipped: new Set(["ineligible", "read-failed", "changed-since-preview", "already-set"]),
  interrupted: new Set(["recover-before-retry"]),
};
const uuid = /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;

function sanitizeCatalogReport(report, revision) {
  if (!report || report.kind !== "catalog" || report.consent !== true || !["0.1.0-alpha.6", "0.1.0-rc.1", "0.1.0-rc.2"].includes(report.version) ||
      typeof report.id !== "string" || !uuid.test(report.id) || typeof revision !== "string" ||
      !/^[a-f0-9]{40}$/.test(revision) || report.revision !== revision || !["x64", "x86"].includes(report.arch) ||
      !Number.isInteger(report.build) || report.build < 10240 || report.build >= 22000 ||
      !Array.isArray(report.operations) || report.operations.length < 1 || report.operations.length > 40) {
    throw new Error("invalid-catalog-report");
  }
  const entries = report.operations.map(operation => {
    if (!operation || !appIds.has(operation.app) || !appActions.has(operation.action) || !appStatuses.has(operation.status) ||
        !(appCodes.has(operation.code) || (typeof operation.code === "string" && /^(?:msi|exe)--?\d{1,10}$/.test(operation.code)))) {
      throw new Error("invalid-catalog-operation");
    }
    return { app: operation.app, action: operation.action, status: operation.status, code: operation.code };
  });
  return { kind: "catalog", id: report.id, version: report.version, revision, arch: report.arch, build: report.build, operations: entries };
}

function sanitizeReport(report, revision) {
  return report?.kind === "catalog" ? sanitizeCatalogReport(report, revision) : sanitizeSetupReport(report, revision);
}

export function sanitizeSetupReport(report, revision) {
  const operations = releases.get(report?.version);
  if (!report || report.consent !== true || typeof report.id !== "string" || !uuid.test(report.id) ||
      typeof revision !== "string" || !/^[a-f0-9]{40}$/.test(revision) || report.revision !== revision ||
      !operations ||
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
    report = sanitizeReport(input, revision);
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
    "UPDATE setup_reports SET state = 'sending', attempts = attempts + 1 WHERE id = (SELECT id FROM setup_reports WHERE state = 'queued' AND next_attempt_at <= unixepoch() ORDER BY next_attempt_at, created_at, id LIMIT 1) RETURNING id, payload, attempts",
  ).first();
  if (!row) return;
  let issue = null;
  let retrySeconds = null;
  try {
    // Claim before sending. A timeout can mean GitHub already saved the issue.
    const payload = JSON.parse(row.payload);
    const sanitized = sanitizeReport({ ...payload, consent: true }, payload.revision);
    const response = await github("/issues", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        title: (sanitized.kind === "catalog" ? "YTF Catalog report " : "YTF Setup report ") + row.id,
        body: "Автоматический обезличенный отчёт.\n\n" + JSON.stringify(sanitized, null, 2),
      }),
    });
    if (response.status === 201) {
      const data = await response.json();
      if (Number.isSafeInteger(data.number) && data.number > 0) issue = data.number;
    } else if (response.status === 429 && row.attempts < 3) {
      // A definite rejection can be retried. Unknown delivery and server errors still require review.
      const header = response.headers.get("Retry-After") || "";
      const seconds = /^\d+$/.test(header) ? Number(header) : (Date.parse(header) - Date.now()) / 1000;
      if (!Number.isFinite(seconds)) retrySeconds = 900;
      else if (seconds <= 86400) retrySeconds = Math.max(60, Math.ceil(seconds));
    }
  } catch {
    // The scheduled event never retries a claimed report automatically.
  }
  if (retrySeconds !== null) {
    await db.prepare("UPDATE setup_reports SET state = 'queued', next_attempt_at = unixepoch() + ? WHERE id = ? AND state = 'sending'")
      .bind(retrySeconds, row.id).run();
  } else {
    await db.prepare("UPDATE setup_reports SET state = ?, issue = ? WHERE id = ? AND state = 'sending'")
      .bind(issue ? "delivered" : "review", issue, row.id).run();
  }
}
