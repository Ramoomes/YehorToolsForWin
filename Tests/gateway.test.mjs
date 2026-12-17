// Offline unit tests. No real GitHub, Cloudflare, Windows or network.
import test from "node:test";
import assert from "node:assert/strict";
import worker from "../Gateway/worker.js";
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
