// Offline unit tests. No real GitHub, Cloudflare, Windows or network.
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import worker from "../Gateway/worker.js";
import { sanitizeSetupReport } from "../Gateway/setup-reports.js";
const ref="a".repeat(40);
const env={GITHUB_TOKEN:"fake",RELEASE_REF:ref,REPORT_LIMITER:{limit:async()=>({success:true})}};
const report={id:"12345678-1234-1234-1234-123456789abc",version:"0.1.0-alpha.2",revision:ref,arch:"x64",build:19045,operations:[{app:"7zip",action:"install",status:"error",code:"msi-1603"}]};
const get=(path="/")=>new Request("https://example.test"+path);
const post=(r=report,type="application/json")=>new Request("https://example.test/report",{method:"POST",headers:{"content-type":type},body:JSON.stringify(r)});
test("health and closed release",async()=>{
  assert.equal((await (await worker.fetch(get(),env)).json()).reportLimiter,true);
  assert.equal((await worker.fetch(get("/bundle"),{})).status,503);
});
test("limiter absent or rejecting",async()=>{
  assert.equal((await worker.fetch(post(),{...env,REPORT_LIMITER:undefined})).status,503);
  assert.equal((await worker.fetch(get("/bundle"),{...env,REPORT_LIMITER:{limit:async()=>({success:false})}})).status,429);
});
test("schema and size",async()=>{
  assert.equal((await worker.fetch(post({...report,arch:"arm64"}),env)).status,400);
  assert.equal((await worker.fetch(post({...report,operations:[{...report.operations[0],code:"C:\\secret"}]}),env)).status,400);
  assert.equal((await worker.fetch(post({...report,extra:"a".repeat(17000)}),env)).status,400);
  assert.equal((await worker.fetch(post(report,"text/plain"),env)).status,415);
  assert.equal((await worker.fetch(get("/contents/README.md"),env)).status,404);
});
test("GitHub content failure exposes only the upstream status",async(t)=>{
  t.mock.method(globalThis,"fetch",async()=>new Response("private response",{status:404}));
  const response=await worker.fetch(get("/bootstrap.ps1"),env);
  assert.equal(response.status,502);
  assert.deepEqual(await response.json(),{error:"github-content-failed",upstreamStatus:404});
});
test("fixed files, sanitized report and retry",async(t)=>{
  const calls=[];let saved;
  t.mock.method(globalThis,"fetch",async(url,init)=>{
    calls.push({url,method:init.method||"GET"});
    assert.equal(init.headers.Authorization,"Bearer fake");
    assert.equal(init.cache,"no-store");
    assert.equal(init.redirect,"manual");
    if(url.includes("/contents/")) return Response.json({type:"file",encoding:"base64",size:3,content:"YWJj"});
    if(url.includes("/issues?")) return Response.json(saved?[saved]:[]);
    const x=JSON.parse(init.body);saved={...x,number:42};return Response.json(saved,{status:201});
  });
  const b=await(await worker.fetch(get("/bundle"),env)).json();
  assert.equal(b.revision,ref);assert.equal(Object.keys(b.files).length,2);
  assert.equal(b.files["Launcher.ps1"].sha256,"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
  const bootstrap=await worker.fetch(get("/bootstrap.ps1"),env);
  assert.equal(bootstrap.status,200);
  assert.equal(bootstrap.headers.get("X-YTF-SHA256"),b.files["Launcher.ps1"].sha256);
  assert.equal(await bootstrap.text(),"abc");
  assert.equal((await worker.fetch(post({...report,secret:"do-not-include"}),env)).status,201);
  assert.ok(!saved.body.includes("do-not-include"));
  assert.equal((await(await worker.fetch(post(),env)).json()).duplicate,true);
  assert.equal(calls.filter(x=>x.method==="POST").length,1);
  assert.ok(calls.every(x=>x.url.startsWith("https://api.github.com/repos/Ramoomes/YehorToolsForWin/")));
});

const alpha3Ref = "c".repeat(40);
const alpha3 = { ...env, RELEASE_REF: alpha3Ref, LEGACY_RELEASE_REF: ref, RELEASE_VERSION: "0.1.0-alpha.3" };
const setupReport = {
  id: report.id, version: "0.1.0-alpha.3", consent: true, revision: alpha3Ref, arch: "x86", build: 19045,
  operations: [{ id: "transparency", status: "applied", code: "verified" }],
};
const postSetup = (value = setupReport, contentType = "application/json") =>
  new Request("https://example.test/setup-report", {
    method: "POST", headers: { "content-type": contentType }, body: JSON.stringify(value),
  });

test("Alpha 3 release is pinned separately from Alpha 2", async (t) => {
  const requests = [];
  t.mock.method(globalThis, "fetch", async (url) => {
    requests.push(new URL(url));
    return Response.json({ type: "file", encoding: "base64", size: 3, content: "YWJj" });
  });
  assert.equal((await worker.fetch(get("/bundle-alpha3"), env)).status, 503);
  const oldBundle = await (await worker.fetch(get("/bundle"), alpha3)).json();
  assert.equal(oldBundle.revision, ref);
  assert.equal(Object.keys(oldBundle.files).length, 2);
  assert.ok(requests.every((url) => url.searchParams.get("ref") === ref));
  requests.length = 0;
  const newBundle = await (await worker.fetch(get("/bundle-alpha3?path=AGENTS.md"), alpha3)).json();
  assert.equal(newBundle.revision, alpha3Ref);
  assert.equal(Object.keys(newBundle.files).length, 10);
  assert.ok(!newBundle.files["AGENTS.md"]);
  assert.ok(newBundle.files["Setup/Engine.ps1"]);
  assert.ok(requests.every((url) => url.searchParams.get("ref") === alpha3Ref));
  assert.deepEqual(await (await worker.fetch(get("/version"), alpha3)).json(), { revision: alpha3Ref, version: "0.1.0-alpha.3" });
  assert.equal((await worker.fetch(get("/bundle"), { ...alpha3, LEGACY_RELEASE_REF: undefined })).status, 503);
});

async function withDatabase(t) {
  const { DatabaseSync } = await import("node:sqlite");
  const { readFileSync } = await import("node:fs");
  const sqlite = new DatabaseSync(":memory:");
  t.after(() => sqlite.close());
  for (const name of ["0001_setup_reports.sql", "0002_setup_retry.sql"]) {
    sqlite.exec(readFileSync(new URL("../Gateway/migrations/" + name, import.meta.url), "utf8"));
  }
  const db = {
    prepare(sql) {
      const statement = sqlite.prepare(sql);
      function query(values) {
        return {
          bind: (...params) => query(params),
          first: async () => statement.get(...values) ?? null,
          run: async () => statement.run(...values),
        };
      }
      return query([]);
    },
  };
  return { ...alpha3, SETUP_REPORTS_ENABLED: "1", SETUP_DB: db };
}

test("Setup reporting requires explicit consent, correct revision, a limiter, and D1", async (t) => {
  const settings = await withDatabase(t);
  assert.equal((await worker.fetch(postSetup(), alpha3)).status, 503);
  assert.equal((await worker.fetch(postSetup(), { ...settings, REPORT_LIMITER: undefined })).status, 503);
  assert.equal((await worker.fetch(postSetup({ ...setupReport, consent: false }), settings)).status, 400);
  assert.equal((await worker.fetch(postSetup({ ...setupReport, revision: ref }), settings)).status, 400);
  assert.equal((await worker.fetch(postSetup(setupReport, "application/jsonp"), settings)).status, 415);
  assert.equal((await worker.fetch(postSetup({ ...setupReport, tooLarge: "a".repeat(17000) }), settings)).status, 400);
  const badOp = { id: "transparency", status: "applied", code: "C:\\private" };
  assert.equal((await worker.fetch(postSetup({ ...setupReport, operations: [badOp] }), settings)).status, 400);
  const [firstOp] = setupReport.operations;
  assert.equal((await worker.fetch(postSetup({ ...setupReport, operations: [firstOp, firstOp] }), settings)).status, 400);
  const limited = { ...settings, REPORT_LIMITER: { limit: async () => ({ success: false }) } };
  assert.equal((await worker.fetch(postSetup(), limited)).status, 429);
});

test("D1 has one receipt for concurrent replay and never stores extra fields", async (t) => {
  const settings = await withDatabase(t);
  const value = {
    ...setupReport, username: "private",
    operations: [{ ...setupReport.operations[0], path: "C:\\private\\user" }],
  };
  const results = await Promise.all([worker.fetch(postSetup(value), settings), worker.fetch(postSetup(value), settings)]);
  assert.deepEqual(results.map((item) => item.status).sort(), [200, 202]);
  const row = await settings.SETUP_DB.prepare("SELECT * FROM setup_reports").first();
  assert.ok(!row.payload.includes("private"));
  assert.equal(row.state, "queued");
  assert.equal((await worker.fetch(postSetup({ ...setupReport, arch: "x64" }), settings)).status, 409);
});

test("Scheduled exporter sends once and holds ambiguous GitHub delivery for review", async (t) => {
  const settings = await withDatabase(t);
  let requests = 0;
  t.mock.method(globalThis, "fetch", async (_url, init) => {
    requests++;
    assert.equal(init.method, "POST");
    if (requests > 1) throw new Error("simulated lost response");
    return Response.json({ number: 42 }, { status: 201 });
  });
  await worker.fetch(postSetup(), settings);
  const next = { ...setupReport, id: "22345678-1234-1234-1234-123456789abc" };
  await worker.fetch(postSetup(next), settings);
  await worker.scheduled(null, settings);
  assert.equal(requests, 0);
  const enabled = { ...settings, SETUP_EXPORT_ENABLED: "1" };
  await Promise.all([worker.scheduled(null, enabled), worker.scheduled(null, enabled)]);
  await worker.scheduled(null, enabled);
  assert.equal(requests, 2);
  assert.equal((await settings.SETUP_DB.prepare("SELECT count(*) AS n FROM setup_reports WHERE state = 'delivered'").first()).n, 1);
  assert.equal((await settings.SETUP_DB.prepare("SELECT count(*) AS n FROM setup_reports WHERE state = 'review'").first()).n, 1);
});

test("Scheduled retention deletes bounded expired D1 reports", async (t) => {
  const settings = await withDatabase(t);
  await worker.fetch(postSetup(), settings);
  await settings.SETUP_DB.prepare("UPDATE setup_reports SET created_at = 1").run();
  await worker.scheduled(null, { ...settings, SETUP_EXPORT_ENABLED: "1" });
  assert.equal(await settings.SETUP_DB.prepare("SELECT id FROM setup_reports").first(), null);
});

const alpha4Ref = "d".repeat(40);
const alpha4 = { ...alpha3, RELEASE_REF: alpha4Ref, RELEASE_VERSION: "0.1.0-alpha.4", ALPHA3_RELEASE_REF: alpha3Ref };

test("Alpha 4 does not replace the Alpha 2 or Alpha 3 bundle", async (t) => {
  const requests = [];
  t.mock.method(globalThis, "fetch", async (url) => {
    requests.push(new URL(url));
    return Response.json({ type: "file", encoding: "base64", size: 3, content: "YWJj" });
  });
  for (const [path, revision, size] of [
    ["/bundle", ref, 2], ["/bundle-alpha3", alpha3Ref, 10], ["/bundle-alpha4", alpha4Ref, 11],
  ]) {
    requests.length = 0;
    const bundle = await (await worker.fetch(get(path), alpha4)).json();
    assert.equal(bundle.revision, revision);
    assert.equal(Object.keys(bundle.files).length, size);
    assert.ok(requests.every(url => url.searchParams.get("ref") === revision));
    assert.equal(Boolean(bundle.files["Setup/Adapters.ps1"]), size === 11);
  }
  assert.equal((await worker.fetch(get("/bundle-alpha4"), alpha3)).status, 503);
  assert.equal((await worker.fetch(get("/bundle-alpha3"), { ...alpha4, ALPHA3_RELEASE_REF: undefined })).status, 503);
  assert.deepEqual(await (await worker.fetch(get("/version"), alpha4)).json(), { revision: alpha4Ref, version: "0.1.0-alpha.4" });
});

test("Alpha 4 only accepts its operations from its pinned release", async (t) => {
  const settings = { ...await withDatabase(t), ...alpha4 };
  const next = {
    ...setupReport, id: "62345678-1234-1234-1234-123456789abc", version: alpha4.RELEASE_VERSION, revision: alpha4Ref,
    operations: [{ id: "search-manual-hdd", status: "applied", code: "verified", details: "local-only" }],
  };
  assert.equal((await worker.fetch(postSetup(next), settings)).status, 202);
  assert.equal((await worker.fetch(postSetup(setupReport), settings)).status, 202);
  assert.equal((await worker.fetch(postSetup({ ...next, revision: alpha3Ref }), settings)).status, 400);
  assert.equal((await worker.fetch(postSetup({ ...next, version: setupReport.version, revision: alpha3Ref }), settings)).status, 400);
  const row = await settings.SETUP_DB.prepare("SELECT payload FROM setup_reports WHERE id = ?").bind(next.id).first();
  assert.equal(JSON.parse(row.payload).operations[0].id, "search-manual-hdd");
  assert.ok(!row.payload.includes("local-only"));
});

const alpha5Ref = "e".repeat(40);
const alpha5 = { ...alpha4, RELEASE_REF: alpha5Ref, RELEASE_VERSION: "0.1.0-alpha.5", ALPHA4_RELEASE_REF: alpha4Ref };

test("Alpha 5 serves an immutable package alongside Alpha 2 through 4", async (t) => {
  const seen = [];
  t.mock.method(globalThis, "fetch", async (url) => {
    seen.push(new URL(url));
    return Response.json({ type: "file", encoding: "base64", size: 3, content: "YWJj" });
  });
  for (const [path, revision, count] of [
    ["/bundle", ref, 2], ["/bundle-alpha3", alpha3Ref, 10], ["/bundle-alpha4", alpha4Ref, 11], ["/bundle-alpha5", alpha5Ref, 13],
  ]) {
    seen.length = 0;
    const response = await worker.fetch(get(path), alpha5);
    assert.equal(response.status, 200);
    const bundle = await response.json();
    assert.equal(bundle.revision, revision);
    assert.equal(Object.keys(bundle.files).length, count);
    assert.ok(seen.every(url => url.searchParams.get("ref") === revision));
    assert.equal(Boolean(bundle.files["Setup/Maintenance.ps1"]), count === 13);
  }
  assert.equal((await worker.fetch(get("/bundle-alpha5"), alpha4)).status, 503);
});

test("Alpha 5 preserves old envelopes and rejects mismatched or private fields", async (t) => {
  const env = { ...await withDatabase(t), ...alpha5 };
  const report = {
    ...setupReport, revision: alpha5Ref, version: alpha5.RELEASE_VERSION, id: "72345678-1234-1234-1234-123456789abc",
    operations: [{ id: "folder-startup-steam", status: "applied", code: "verified", path: "local-secret" }],
  };
  assert.equal((await worker.fetch(postSetup(report), env)).status, 202);
  assert.equal((await worker.fetch(postSetup(report), env)).status, 200);
  assert.equal((await worker.fetch(postSetup({ ...report, version: alpha4.RELEASE_VERSION, revision: alpha4Ref }), env)).status, 400);
  assert.equal((await worker.fetch(postSetup(setupReport), env)).status, 202);
  const row = await env.SETUP_DB.prepare("SELECT payload FROM setup_reports WHERE id = ?").bind(report.id).first();
  assert.ok(!row.payload.includes("local-secret"));
});

test("GitHub 429 retries after the deadline, while an accepted issue is sent once", async (t) => {
  const env = { ...await withDatabase(t), ...alpha5, SETUP_EXPORT_ENABLED: "1" };
  await worker.fetch(postSetup(), env);
  let calls = 0;
  t.mock.method(globalThis, "fetch", async () => {
    calls++;
    return calls === 1 ? new Response(null, { status: 429, headers: { "Retry-After": "1200" } }) :
      Response.json({ number: 42 }, { status: 201 });
  });
  await worker.scheduled(null, env);
  await worker.scheduled(null, env);
  assert.equal(calls, 1);
  const row = await env.SETUP_DB.prepare("SELECT state, attempts, next_attempt_at FROM setup_reports").first();
  assert.equal(row.state, "queued");
  assert.equal(row.attempts, 1);
  assert.ok(row.next_attempt_at > Date.now() / 1000 + 1000);
  await env.SETUP_DB.prepare("UPDATE setup_reports SET next_attempt_at = 0").run();
  await Promise.all([worker.scheduled(null, env), worker.scheduled(null, env)]);
  assert.equal(calls, 2);
  const delivered = await env.SETUP_DB.prepare("SELECT state, issue FROM setup_reports").first();
  assert.deepEqual({ ...delivered }, { state: "delivered", issue: 42 });
});

const alpha6Ref = "f".repeat(40);
const alpha6 = { ...alpha5, RELEASE_REF: alpha6Ref, RELEASE_VERSION: "0.1.0-alpha.6", ALPHA5_RELEASE_REF: alpha5Ref };

test("Alpha 6 manifest and previous bundles resolve only from their own commits", async (t) => {
  const paths = [];
  t.mock.method(globalThis, "fetch", async (url) => {
    paths.push(new URL(url));
    return Response.json({ type: "file", encoding: "base64", size: 3, content: "YWJj" });
  });
  for (const [route, revision, count] of [
    ["/bundle-alpha6", alpha6Ref, 15], ["/bundle-alpha5", alpha5Ref, 13],
    ["/bundle-alpha4", alpha4Ref, 11], ["/bundle-alpha3", alpha3Ref, 10], ["/bundle", ref, 2],
  ]) {
    paths.length = 0;
    const response = await worker.fetch(get(route), alpha6);
    assert.equal(response.status, 200);
    const bundle = await response.json();
    assert.equal(bundle.revision, revision);
    assert.equal(Object.keys(bundle.files).length, count);
    assert.equal(Boolean(bundle.files["Setup/Wizard.ps1"]), count === 15);
    assert.equal(Boolean(bundle.files["Catalog/Applications.ps1"]), count === 15);
    assert.ok(paths.every(path => path.searchParams.get("ref") === revision));
  }
  assert.equal((await worker.fetch(get("/bundle-alpha6"), alpha5)).status, 503);
  assert.equal((await worker.fetch(get("/bundle-alpha5"), { ...alpha6, ALPHA5_RELEASE_REF: "" })).status, 503);
});

test("Alpha 6 setting reports include new IDs and keep wizard data local", async (t) => {
  const settings = { ...await withDatabase(t), ...alpha6 };
  const updated = {
    ...setupReport, id: "92345678-1234-1234-1234-123456789abc", version: alpha6.RELEASE_VERSION, revision: alpha6Ref,
    operations: [{ id: "power-balanced-ac", status: "applied", code: "verified", path: "private-path" }],
    details: { apps: ["local-program"], memory: "private-metric" },
  };
  assert.equal((await worker.fetch(postSetup(updated), settings)).status, 202);
  assert.equal((await worker.fetch(postSetup({ ...updated, version: alpha5.RELEASE_VERSION, revision: alpha5Ref }), settings)).status, 400);
  const row = await settings.SETUP_DB.prepare("SELECT payload FROM setup_reports WHERE id = ?").bind(updated.id).first();
  assert.deepEqual(JSON.parse(row.payload).operations, [{ id: "power-balanced-ac", status: "applied", code: "verified" }]);
  assert.doesNotMatch(row.payload, /private-path|local-program|private-metric/);
});

test("Alpha 6 catalog requires consent and a pinned revision and queues one redacted issue", async (t) => {
  const settings = { ...await withDatabase(t), ...alpha6, SETUP_EXPORT_ENABLED: "1" };
  const catalog = {
    ...report, kind: "catalog", id: "a2345678-1234-1234-1234-123456789abc", version: alpha6.RELEASE_VERSION, revision: alpha6Ref,
    consent: true, root: "private-library", operations: [{ app: "firefox-esr", action: "install", status: "ok", code: "restart-required", filename: "private-file" }],
  };
  assert.equal((await worker.fetch(postSetup({ ...catalog, consent: false }), settings)).status, 400);
  assert.equal((await worker.fetch(postSetup({ ...catalog, revision: alpha5Ref }), settings)).status, 400);
  assert.equal((await worker.fetch(postSetup(catalog), { ...settings, REPORT_LIMITER: { limit: async () => ({ success: false }) } })).status, 429);
  assert.equal((await worker.fetch(post(catalog), settings)).status, 400);
  const deliveries = await Promise.all([worker.fetch(postSetup(catalog), settings), worker.fetch(postSetup(catalog), settings)]);
  assert.deepEqual(deliveries.map(value => value.status).sort(), [200,202]);
  assert.equal((await worker.fetch(postSetup({ ...catalog, arch: "x86" }), settings)).status, 409);
  let attempts = 0;
  t.mock.method(globalThis, "fetch", async (_url, init) => {
    attempts++;
    assert.equal(init.method, "POST");
    const issue = JSON.parse(init.body);
    assert.match(issue.title, /^YTF Catalog report /);
    assert.doesNotMatch(issue.body, /private-library|private-file/);
    return Response.json({ number: 42 }, { status: 201 });
  });
  await worker.scheduled({}, settings);
  await worker.scheduled({}, settings);
  assert.equal(attempts, 1);
});

const rcRef = "1".repeat(40);
const rc = { ...alpha6, RELEASE_REF: rcRef, RELEASE_VERSION: "0.1.0-rc.1", ALPHA6_RELEASE_REF: alpha6Ref, RC_DELIVERY_ENABLED: "1" };

test("RC bootstrap, manifest and bundle are pinned to the same exact SHA", async (t) => {
  const sources = new Map([
    ["Bootstrap.ps1", readFileSync(new URL("../Bootstrap.ps1", import.meta.url))],
    ["Catalog/release-files.json", readFileSync(new URL("../Catalog/release-files.json", import.meta.url))],
  ]);
  const manifest = JSON.parse(sources.get("Catalog/release-files.json"));
  // This fixture exercises the unchanged RC1 transport, independently of the checkout's RC2 release.
  manifest.Version = rc.RELEASE_VERSION;
  sources.set("Catalog/release-files.json", Buffer.from(JSON.stringify(manifest)));
  for (const name of Object.keys(manifest.Files)) sources.set(name, readFileSync(new URL("../" + name, import.meta.url)));
  const requested = [];
  let inflight = 0;
  let peak = 0;
  t.mock.method(globalThis, "fetch", async (input) => {
    const url = new URL(input);
    const name = url.pathname.split("/contents/")[1];
    requested.push([name, url.searchParams.get("ref")]);
    inflight++;
    peak = Math.max(peak, inflight);
    await new Promise(resolve => setImmediate(resolve));
    inflight--;
    const bytes = sources.get(name);
    assert.ok(bytes);
    return Response.json({ type: "file", encoding: "base64", size: bytes.length, content: bytes.toString("base64") });
  });
  const prefix = "/rc1/" + rcRef;
  for (const [route, name] of [["bootstrap.ps1", "Bootstrap.ps1"], ["manifest.json", "Catalog/release-files.json"]]) {
    const response = await worker.fetch(get(prefix + "/" + route), rc);
    assert.equal(response.status, 200);
    assert.deepEqual(Buffer.from(await response.arrayBuffer()), sources.get(name));
  }
  const packet = await (await worker.fetch(get(prefix + "/bundle.json"), rc)).json();
  assert.equal(packet.revision, rcRef);
  assert.equal(packet.version, manifest.Version);
  assert.deepEqual(Object.keys(packet.files).sort(), Object.keys(manifest.Files).sort());
  for (const [name, item] of Object.entries(packet.files)) {
    assert.equal(item.sha256, manifest.Files[name]);
    assert.deepEqual(Buffer.from(item.content, "base64"), sources.get(name));
  }
  assert.ok(requested.every(([name, sha]) => sources.has(name) && sha === rcRef));
  assert.ok(peak <= 5);
  assert.equal((await worker.fetch(get(prefix + "/manifest.json"), { ...rc, RC_DELIVERY_ENABLED: "0" })).status, 503);
  assert.equal((await worker.fetch(get("/rc1/" + alpha6Ref + "/bootstrap.ps1"), rc)).status, 503);
  assert.equal((await worker.fetch(get("/bundle-alpha6"), rc)).status, 200);
  assert.ok(requested.slice(-15).every(([, sha]) => sha === alpha6Ref));
});

test("RC2 report keeps opted-in operations and omits plan details", () => {
  const sanitized = sanitizeSetupReport({
    id: report.id, version: "0.1.0-rc.2", revision: rcRef, arch: "x64", build: 19045,
    consent: true, findings: ["private diagnosis"], operations: [{ id: "transparency", status: "applied", code: "verified" }],
  }, rcRef);
  assert.equal(sanitized.version, "0.1.0-rc.2");
  assert.deepEqual(sanitized.operations, [{ id: "transparency", status: "applied", code: "verified" }]);
  assert.ok(!Object.hasOwn(sanitized, "findings"));
});
