import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { execFile } from 'node:child_process';
import { access, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import https from 'node:https';
import path from 'node:path';
import os from 'node:os';
import { promisify } from 'node:util';
import { test } from 'node:test';

const exec = promisify(execFile);
const pwsh = process.env.YTF_TEST_POWERSHELL ?? 'pwsh';
const revision = 'c'.repeat(40);
const differentRevision = 'd'.repeat(40);
const digest = (bytes) => createHash('sha256').update(bytes).digest('hex');

test('RC2 release over a local HTTPS origin', { timeout: 120_000 }, async (t) => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'ytf-rc2-'));
  const assets = path.join(root, 'assets');
  const cert = path.join(root, 'cert.pem');
  const key = path.join(root, 'key.pem');
  const calls = [];
  let server;
  let mode;
  let failures = [];
  const separateRelease = '/rc2/' + differentRevision;
  const base = '/rc2/' + revision;
  const files = ['bootstrap.ps1', 'manifest.json', 'bundle.json'];

  try {
    await exec('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
      '-subj', '/CN=127.0.0.1', '-addext', 'subjectAltName=IP:127.0.0.1', '-keyout', key, '-out', cert]);
    await exec(pwsh, ['-NoProfile', '-NonInteractive', '-File', 'Tools/New-Rc2Distribution.ps1',
      '-Revision', revision, '-OutputPath', assets]);
    const release = path.join(assets, 'rc2', revision);
    const versionBytes = await readFile(path.join(assets, 'version.json'));
    const version = JSON.parse(versionBytes);
    const responses = new Map([['/version.json', versionBytes]]);
    for (const name of files) responses.set(base + '/' + name, await readFile(path.join(release, name)));
    for (const name of files) responses.set(separateRelease + '/' + name, responses.get(base + '/' + name));
    await t.test('public directory includes only release assets and independently matching pins', async () => {
      assert.deepEqual((await readdir(assets)).sort(), ['_headers', 'rc2', 'version.json']);
      assert.deepEqual((await readdir(release)).sort(), [...files].sort());
      assert.equal(version.version, '0.1.0-rc.2');
      assert.equal(version.revision, revision);
      assert.equal(version.reports, false);
      assert.equal(digest(responses.get(base + '/bootstrap.ps1')), version.bootstrapSha256);
      assert.equal(digest(responses.get(base + '/manifest.json')), version.manifestSha256);
      const manifest = JSON.parse(responses.get(base + '/manifest.json'));
      const bundle = JSON.parse(responses.get(base + '/bundle.json'));
      assert.equal(bundle.revision, revision);
      assert.deepEqual(Object.keys(bundle.files).sort(), Object.keys(manifest.Files).sort());
      for (const [name, bytes] of Object.entries(bundle.files)) {
        assert.equal(digest(Buffer.from(bytes.content, 'base64')), manifest.Files[name]);
        assert.equal(bytes.sha256, manifest.Files[name]);
      }
    });
    server = https.createServer({ cert: await readFile(cert), key: await readFile(key) }, (req, res) => {
      calls.push(req.url);
      if (req.method !== 'GET' || !responses.has(req.url) || mode === 'missing' && req.url.endsWith('/manifest.json')) {
        res.writeHead(404).end();
        return;
      }
      if (req.url.endsWith('/bootstrap.ps1') && failures.length) {
        res.writeHead(failures.shift(), { 'Retry-After': '0' }).end();
        return;
      }
      const bytes = responses.get(req.url);
      if (mode === 'tamper-bootstrap' && req.url.endsWith('/bootstrap.ps1')) {
        const untrusted = Buffer.from('throw "untrusted code ran"');
        res.writeHead(200, { 'Content-Length': untrusted.length }).end(untrusted);
        return;
      }
      if (mode === 'tamper' && req.url.endsWith('/bundle.json')) {
        const bundle = JSON.parse(bytes);
        bundle.files['Launcher.ps1'].content = 'YWJj';
        const damaged = JSON.stringify(bundle);
        res.writeHead(200, { 'Content-Length': Buffer.byteLength(damaged) }).end(damaged);
        return;
      }
      if (mode === 'truncate' && req.url.endsWith('/bundle.json')) {
        mode = undefined;
        res.writeHead(200, { 'Content-Length': bytes.length });
        res.end(bytes.subarray(0, 200));
        return;
      }
      res.writeHead(200, { 'Content-Length': bytes.length }).end(bytes);
    });
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const gateway = 'https://127.0.0.1:' + server.address().port + '/';
    const command = async (ref) => (await exec(pwsh, ['-NoProfile', '-NonInteractive', '-File',
      'Tools/New-LaunchCommand.ps1', '-Revision', ref, '-GatewayUri', gateway, '-SelfTest'])).stdout;
    const prepared = path.join(root, 'launch.ps1');
    await writeFile(prepared, '\uFEFF' + await command(revision), 'utf8');
    const another = path.join(root, 'changed-release.ps1');
    await writeFile(another, '\uFEFF' + await command(differentRevision), 'utf8');
    const run = async (name, script = prepared) => {
      const local = path.join(root, name);
      await mkdir(local, { recursive: true });
      return exec(pwsh, ['-NoProfile', '-NonInteractive', '-File', script], {
        timeout: 35_000,
        env: { ...process.env, LOCALAPPDATA: local, SSL_CERT_FILE: cert },
      });
    };
    await t.test('429 and 503 retry; pinned verified files then execute SelfTest', async () => {
      failures = [429, 503];
      const { stdout } = await run('trusted');
      assert.match(stdout, /Syntax: 15\/15/);
      assert.match(stdout, /Applications: 8/);
      assert.match(stdout, /YehorSetup: 40 rules/);
      assert.deepEqual(calls.splice(0), [base + '/bootstrap.ps1', base + '/bootstrap.ps1',
        base + '/bootstrap.ps1', base + '/manifest.json', base + '/bundle.json']);
    });
    await t.test('corrupt bootstrap is never invoked', async () => {
      calls.length = 0;
      mode = 'tamper-bootstrap';
      await assert.rejects(run('corrupt-bootstrap'), (error) =>
        /Неверная контрольная сумма загрузчика/.test(error.stderr) && !/untrusted code ran/.test(error.stderr));
      assert.deepEqual(calls.splice(0), [base + '/bootstrap.ps1']);
    });
    await t.test('corrupt payload and missing file fail before module execution', async () => {
      calls.length = 0;
      mode = 'tamper';
      await assert.rejects(run('corrupt'), (error) => /integrity-check-failed/.test(error.stderr));
      const releases = path.join(root, 'corrupt', 'YehorToolsForWin', 'Versions');
      assert.deepEqual(await readdir(releases), ['launcher-' + revision + '.ps1']);
      mode = 'missing';
      await assert.rejects(run('missing'), (error) => /404/.test(error.stderr));
      assert.equal(calls.filter((url) => url.endsWith('/manifest.json')).length, 2);
      calls.length = 0;
    });
    await t.test('interrupted response is retried from the beginning', async () => {
      calls.length = 0;
      mode = 'truncate';
      const { stdout } = await run('truncated');
      assert.match(stdout, /Syntax: 15\/15/);
      assert.equal(calls.filter((url) => url.endsWith('/bundle.json')).length, 2);
      calls.length = 0;
    });
    await t.test('replacement release cannot substitute a previously pinned revision', async () => {
      mode = undefined;
      await assert.rejects(run('trusted', another), (error) => /unexpected-release-revision/.test(error.stderr));
      await access(path.join(root, 'trusted', 'YehorToolsForWin', 'Versions', revision, 'Launcher.ps1'));
      calls.length = 0;
    });
    await new Promise((resolve) => server.close(resolve));
    server = null;
    await t.test('warm verified release succeeds with the HTTPS server offline', async () => {
      const { stdout } = await run('trusted');
      assert.match(stdout, /YehorSetup: 40 rules/);
    });
  } finally {
    if (server) await new Promise((resolve) => server.close(resolve));
    await rm(root, { recursive: true, force: true });
  }
});
