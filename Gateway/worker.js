import { exportSetupReport, pruneSetupReports, receiveSetupReport } from "./setup-reports.js";

const repo = "Ramoomes/YehorToolsForWin";
const allowedFiles = ["Launcher.ps1", "Catalog/apps.json"];
const alpha3Files = [
  ...allowedFiles, "YehorSetup.ps1", "Restore-YehorSetup.ps1",
  "Setup/Platform.ps1", "Setup/Engine.ps1", "Setup/Catalog.ps1",
  "Setup/Diagnostics.ps1", "Setup/Console.ps1", "Setup/Reports.ps1",
];
const alpha3Version = "0.1.0-alpha.3";
const alpha4Version = "0.1.0-alpha.4";
const alpha4Files = [...alpha3Files, "Setup/Adapters.ps1"];
const alpha5Version = "0.1.0-alpha.5";
const alpha5Files = [...alpha4Files, "Setup/Startup.ps1", "Setup/Maintenance.ps1"];
const alpha6Version = "0.1.0-alpha.6";
const alpha6Files = [...alpha5Files, "Setup/Wizard.ps1", "Catalog/Applications.ps1"];
const rcVersion = "0.1.0-rc.1";
const releases = [
  [rcVersion, "/bundle-rc1", alpha6Files, null],
  [alpha6Version, "/bundle-alpha6", alpha6Files, "ALPHA6_RELEASE_REF"],
  [alpha5Version, "/bundle-alpha5", alpha5Files, "ALPHA5_RELEASE_REF"],
  [alpha4Version, "/bundle-alpha4", alpha4Files, "ALPHA4_RELEASE_REF"],
  [alpha3Version, "/bundle-alpha3", alpha3Files, "ALPHA3_RELEASE_REF"],
];
const expectedRef = /^[a-f0-9]{40}$/;
const appIds = new Set(["7zip", "sumatra", "notepadpp", "core"]);
const actions = new Set(["install", "launch", "session"]);
const statuses = new Set(["ok", "skipped", "error"]);
const codes = new Set(["already-present","folder-exists","verified-path","download-failed","hash-failed","install-failed","verify-failed","process-started","launch-failed","not-found","unexpected"]);
const json = (data, status=200) => Response.json(data,{status,headers:{"Cache-Control":"no-store","X-Content-Type-Options":"nosniff"}});
class GitHubContentError extends Error {
  constructor(code,status) {
    super(code);
    this.status = status;
  }
}
function gh(env,path,init={}) {
  return fetch("https://api.github.com/repos/"+repo+path,{
    cache:"no-store", ...init, redirect:"manual", headers:{
      Authorization:"Bearer "+env.GITHUB_TOKEN,
      Accept:"application/vnd.github+json",
      "X-GitHub-Api-Version":"2022-11-28",
      "User-Agent":"YehorTools-Gateway",
      ...(init.headers||{})
    }
  });
}
async function content(env,path) {
  if (typeof env.GITHUB_TOKEN!=="string" || !/^[\x21-\x7e]+$/.test(env.GITHUB_TOKEN)) {
    throw new GitHubContentError("github-authorization-format");
  }
  let response;
  try {
    response = await gh(env,"/contents/"+path+"?ref="+env.RELEASE_REF);
  } catch {
    throw new GitHubContentError("github-request-failed");
  }
  if (!response.ok) throw new GitHubContentError("github-content-failed",response.status);
  const item = await response.json();
  if (item.type!=="file"||item.encoding!=="base64"||item.size>131072) throw new Error("invalid file");
  const b64=item.content.replace(/\s/g,"");
  const bytes=Uint8Array.from(atob(b64),c=>c.charCodeAt(0));
  const sha=Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",bytes)),b=>b.toString(16).padStart(2,"0")).join("");
  return {content:b64,sha256:sha};
}
async function limited(env,request,key) {
  if (!env.REPORT_LIMITER) return false;
  const ip=request.headers.get("CF-Connecting-IP")||"unknown";
  return (await env.REPORT_LIMITER.limit({key:key+":ip:"+ip})).success &&
         (await env.REPORT_LIMITER.limit({key:key+":global"})).success;
}
async function readSmall(request) {
  const reader=request.body?.getReader();
  if (!reader) throw new Error("empty");
  let size=0; const chunks=[];
  for (;;) {
    const {value,done}=await reader.read();
    if(done) break;
    size+=value.length;
    if(size>16384) { await reader.cancel(); throw new Error("too large"); }
    chunks.push(value);
  }
  const all=new Uint8Array(size); let off=0;
  for(const chunk of chunks){all.set(chunk,off);off+=chunk.length;}
  return JSON.parse(new TextDecoder("utf-8",{fatal:true}).decode(all));
}
function sanitize(r) {
  if (!r || typeof r!=="object" || typeof r.id!=="string" || !/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(r.id) ||
      typeof r.revision!=="string" || !/^[a-f0-9]{40}$/.test(r.revision) || typeof r.version!=="string" || !/^0\.1\.\d{1,3}-alpha\.\d{1,3}$/.test(r.version) ||
      !["x86","x64"].includes(r.arch)||!Number.isInteger(r.build)||r.build<10240||r.build>=22000||
      !Array.isArray(r.operations)||r.operations.length<1||r.operations.length>40) throw new Error("schema");
  if (r.version === alpha6Version) throw new Error("catalog-report-endpoint");
  const operations=r.operations.map(o=>{
    if (!o||!appIds.has(o.app)||!actions.has(o.action)||!statuses.has(o.status)||
        !(codes.has(o.code)|| (typeof o.code==="string" && /^msi--?\d{1,10}$/.test(o.code)))) throw new Error("operation");
    return {app:o.app,action:o.action,status:o.status,code:o.code};
  });
  return {id:r.id,version:r.version,revision:r.revision,arch:r.arch,build:r.build,operations};
}
export default {
  async scheduled(_controller, env) {
    if (!env.SETUP_DB) return;
    await pruneSetupReports(env.SETUP_DB);
    if (env.SETUP_REPORTS_ENABLED === "1" && env.SETUP_EXPORT_ENABLED === "1" && env.GITHUB_TOKEN) {
      await exportSetupReport(env.SETUP_DB, (path, init) => gh(env, path, init));
    }
  },
  async fetch(request,env) {
    const path=new URL(request.url).pathname;
    const ready=Boolean(env.GITHUB_TOKEN && expectedRef.test(env.RELEASE_REF||""));
    const releaseIndex = releases.findIndex(([version]) => version === env.RELEASE_VERSION);
    const activeReleases = releaseIndex < 0 ? [] : releases.slice(releaseIndex);
    const revisions = Object.fromEntries(activeReleases.map(([version, , , binding], i) =>
      [version, i === 0 ? env.RELEASE_REF : env[binding]]));
    const legacyRef = activeReleases.length ? env.LEGACY_RELEASE_REF : env.RELEASE_REF;
    if(request.method==="GET"&&path==="/") return json({service:"YehorToolsForWin",version:"0.1-alpha.2",status:"online",configured:Boolean(env.GITHUB_TOKEN),releaseReady:ready,reportLimiter:Boolean(env.REPORT_LIMITER)});
    if(!ready) return json({error:"release-not-configured"},503);
    try {
      if (request.method === "GET" && path === "/version") {
        if (!activeReleases.length) return json({error:"setup-release-not-configured"},503);
        if (!(await limited(env,request,"version"))) return json({error:"rate-limit-or-disabled"},429);
        return json({revision:env.RELEASE_REF,version:env.RELEASE_VERSION});
      }
      const pin = request.method === "GET" && path.match(/^\/rc1\/([a-f0-9]{40})\/(bootstrap\.ps1|manifest\.json|bundle\.json)$/);
      if (pin && (env.RC_DELIVERY_ENABLED !== "1" || revisions[rcVersion] !== pin[1])) {
        return json({error:"release-not-configured"},503);
      }
      if (pin && pin[2] !== "bundle.json") {
        if (!(await limited(env,request,pin[2]))) return json({error:"rate-limit-or-disabled"},429);
        const name = pin[2] === "bootstrap.ps1" ? "Bootstrap.ps1" : "Catalog/release-files.json";
        const file = await content({...env,RELEASE_REF:pin[1]},name);
        return new Response(Uint8Array.from(atob(file.content), c => c.charCodeAt(0)), {headers:{
          "Content-Type": pin[2] === "manifest.json" ? "application/json" : "text/plain; charset=utf-8",
          "Cache-Control":"no-store",
          "X-Content-Type-Options":"nosniff"
        }});
      }
      const bundle = request.method === "GET" && releases.find(([, route]) => path === route || (pin && route === "/bundle-rc1"));
      if (bundle) {
        const [version, , files] = bundle;
        if (version === rcVersion && env.RC_DELIVERY_ENABLED !== "1") return json({error:"release-not-configured"},503);
        const revision = revisions[version];
        if (!expectedRef.test(revision || "")) return json({error:"setup-release-not-configured"},503);
        if (!(await limited(env,request,path.slice(1)))) return json({error:"rate-limit-or-disabled"},429);
        const entries = [];
        for (let index = 0; index < files.length; index += 5) {
          entries.push(...await Promise.all(files.slice(index, index + 5).map(async name =>
            [name, await content({...env,RELEASE_REF:revision},name)])));
        }
        return json({revision,version,files:Object.fromEntries(entries)});
      }
      if (request.method === "POST" && path === "/setup-report") {
        if (!activeReleases.length) return json({error:"setup-release-not-configured"},503);
        return await receiveSetupReport(request,env,{limited,readSmall,json,revisions});
      }
      if(request.method==="GET"&&path==="/bootstrap.ps1") {
        if (!expectedRef.test(legacyRef||"")) return json({error:"legacy-not-configured"},503);
        if (!(await limited(env,request,"download"))) return json({error:"rate-limit-or-disabled"},429);
        const f=await content({...env,RELEASE_REF:legacyRef},"Bootstrap.ps1");
        return new Response(Uint8Array.from(atob(f.content),c=>c.charCodeAt(0)),{headers:{
          "Content-Type":"text/plain; charset=utf-8",
          "Cache-Control":"no-store",
          "X-Content-Type-Options":"nosniff",
          "X-YTF-SHA256":f.sha256
        }});
      }
      if(request.method==="GET"&&path==="/bundle") {
        if (!expectedRef.test(legacyRef||"")) return json({error:"legacy-not-configured"},503);
        if (!(await limited(env,request,"bundle"))) return json({error:"rate-limit-or-disabled"},429);
        const files={};
        for(const name of allowedFiles) files[name]=await content({...env,RELEASE_REF:legacyRef},name);
        return json({revision:legacyRef,files});
      }
      if(request.method==="POST"&&path==="/report") {
        if (!env.REPORT_LIMITER) return json({error:"reporting-disabled"},503);
        if (!(await limited(env,request,"report"))) return json({error:"rate-limit"},429);
        if (!(request.headers.get("content-type")||"").toLowerCase().startsWith("application/json")) return json({error:"invalid-content-type"},415);
        if (Number(request.headers.get("content-length")||0)>16384) return json({error:"report-too-large"},413);
        let report;
        try { report=sanitize(await readSmall(request)); } catch { return json({error:"invalid-report"},400); }
        const failed=report.operations.some(o=>o.status==="error");
        const title="YTF "+(failed?"error":"result")+" "+report.id;
        const body="Автоматический отчёт (непроверенные клиентские данные).\n\n"+JSON.stringify(report,null,2);
        // Best effort: recover lost acknowledgements from recent issues; not atomic.
        const recent=await gh(env,"/issues?state=all&sort=created&direction=desc&per_page=50");
        if(!recent.ok) return json({error:"github-report-lookup-failed"},502);
        const previous=(await recent.json()).find(i=>!i.pull_request && i.title===title && i.body===body);
        if(previous) return json({accepted:true,issue:previous.number,duplicate:true});
        const result=await gh(env,"/issues",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({title,body})});
        if(result.status!==201) return json({error:"github-report-failed"},502);
        const issue=await result.json();
        return json({accepted:true,issue:issue.number},201);
      }
      return json({error:"not-found"},404);
    } catch (error) {
      if (error instanceof GitHubContentError) {
        return json({error:error.message,upstreamStatus:error.status},502);
      }
      return json({error:"gateway-failed"},502);
    }
  }
};
