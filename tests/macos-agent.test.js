const test = require('node:test');
const assert = require('node:assert/strict');
const childProcess = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');

const repoRoot = path.resolve(__dirname, '..');
const agentScript = path.join(repoRoot, 'macos', 'run-mac-monitor.js');
const installScript = path.join(repoRoot, 'macos', 'install-launch-agent.sh');
const uninstallScript = path.join(repoRoot, 'macos', 'uninstall-launch-agent.sh');
const plistTemplate = path.join(repoRoot, 'macos', 'com.pomeva.apple-mac-monitor.plist');
const macosReadme = path.join(repoRoot, 'macos', 'README.md');
const rootReadme = path.join(repoRoot, 'README.md');
const runnerShell = path.join(repoRoot, 'macos', 'run-mac-monitor.sh');

function runAgent(args, env = {}) {
  return new Promise((resolve) => {
    const child = childProcess.spawn(process.execPath, [agentScript, ...args], {
      cwd: repoRoot,
      env: {
        ...process.env,
        APPLE_MONITOR_LOCAL_SCRIPT_TOKEN: '',
        LOCAL_SCRIPT_TOKEN: '',
        ...env,
      },
      stdio: ['ignore', 'pipe', 'pipe'],
    });

    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (chunk) => {
      stdout += chunk.toString('utf8');
    });
    child.stderr.on('data', (chunk) => {
      stderr += chunk.toString('utf8');
    });
    child.on('close', (code) => {
      resolve({ code, stdout, stderr });
    });
  });
}

function listen(server) {
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      const address = server.address();
      resolve(`http://127.0.0.1:${address.port}`);
    });
  });
}

function close(server) {
  return new Promise((resolve, reject) => {
    server.close((error) => {
      if (error) reject(error);
      else resolve();
    });
  });
}

async function readJsonBody(req) {
  const chunks = [];
  for await (const chunk of req) {
    chunks.push(chunk);
  }
  return JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
}

test('macOS agent dry-run claims server local events and acknowledges delivery', async () => {
  const requests = [];
  const server = http.createServer(async (req, res) => {
    requests.push({
      method: req.method,
      url: req.url,
      authorization: req.headers.authorization,
    });

    if (req.method === 'GET' && req.url === '/api/local/events') {
      res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' });
      res.end(
        JSON.stringify({
          ok: true,
          events: [
            {
              id: 42,
              payload: {
                canonicalUrl: 'https://www.apple.com.cn/shop/product/g1cepch/a',
                title: 'Refurbished Mac Studio Apple M3 Ultra',
                productId: 'g1cepch-a',
                price: 'RMB 92,399',
              },
            },
          ],
        }),
      );
      return;
    }

    if (req.method === 'POST' && req.url === '/api/local/events/42/ack') {
      const body = await readJsonBody(req);
      requests[requests.length - 1].body = body;
      res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: true }));
      return;
    }

    res.writeHead(404, { 'content-type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify({ ok: false, error: 'not_found' }));
  });

  const baseUrl = await listen(server);
  try {
    const result = await runAgent(['--once', '--dry-run'], {
      APPLE_MONITOR_SERVER_URL: baseUrl,
      LOCAL_SCRIPT_TOKEN: 'local-token-123',
    });

    assert.equal(result.code, 0, result.stderr);
    assert.match(result.stdout, /dry-run/i);
    assert.equal(requests.length, 2);
    assert.equal(requests[0].authorization, 'Bearer local-token-123');
    assert.equal(requests[1].authorization, 'Bearer local-token-123');
    assert.deepEqual(requests[1].body, { status: 'delivered' });
  } finally {
    await close(server);
  }
});

test('macOS agent exits with a clear error when no local script token is configured', async () => {
  const result = await runAgent(['--once', '--dry-run'], {
    APPLE_MONITOR_SERVER_URL: 'http://127.0.0.1:9',
  });

  assert.notEqual(result.code, 0);
  assert.match(`${result.stdout}\n${result.stderr}`, /LOCAL_SCRIPT_TOKEN/);
});

test('macOS launchd installer files define a user LaunchAgent lifecycle', () => {
  const installSource = fs.readFileSync(installScript, 'utf8');
  const uninstallSource = fs.readFileSync(uninstallScript, 'utf8');
  const plistSource = fs.readFileSync(plistTemplate, 'utf8');
  const runnerShellSource = fs.readFileSync(runnerShell, 'utf8');

  assert.match(installSource, /launchctl bootstrap/);
  assert.match(installSource, /launchctl bootout/);
  assert.match(installSource, /LOCAL_SCRIPT_TOKEN/);
  assert.match(installSource, /APPLE_MONITOR_SERVER_URL/);
  assert.match(installSource, /chmod 600/);
  assert.match(installSource, /run-mac-monitor\.sh/);
  assert.match(uninstallSource, /launchctl bootout/);
  assert.match(uninstallSource, /com\.pomeva\.apple-mac-monitor/);
  assert.match(plistSource, /<key>RunAtLoad<\/key>/);
  assert.match(plistSource, /<key>KeepAlive<\/key>/);
  assert.match(plistSource, /__RUNNER_PATH__/);
  assert.match(runnerShellSource, /\/opt\/homebrew\/bin/);
  assert.match(runnerShellSource, /\/usr\/local\/bin/);
});

test('macOS documentation explains dry-run and launchd setup', () => {
  const macosReadmeSource = fs.readFileSync(macosReadme, 'utf8');
  const rootReadmeSource = fs.readFileSync(rootReadme, 'utf8');

  assert.match(rootReadmeSource, /macos\//);
  assert.match(rootReadmeSource, /install-launch-agent\.sh/);
  assert.match(macosReadmeSource, /LOCAL_SCRIPT_TOKEN/);
  assert.match(macosReadmeSource, /APPLE_MONITOR_SERVER_URL/);
  assert.match(macosReadmeSource, /--dry-run/);
  assert.match(macosReadmeSource, /install-launch-agent\.sh/);
  assert.match(macosReadmeSource, /uninstall-launch-agent\.sh/);
});
