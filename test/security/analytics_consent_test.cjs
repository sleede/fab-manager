/* eslint-env node */
// CHROME_BIN=/path/to/chrome node --test test/security/analytics_consent_test.cjs
const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn } = require('node:child_process');

test('withdrawal stops explicit and automatic Analytics requests in open tabs', async t => {
  const fixture = path.resolve(__dirname, '../fixtures/files/analytics');
  const src = path.resolve('app/frontend/src/javascript');
  const assets = {
    '/angular.js': require.resolve('angular/angular.js'),
    '/angular-cookies.js': require.resolve('angular-cookies/angular-cookies.js'),
    '/moment.js': require.resolve('moment/min/moment.min.js'),
    '/gtm.js': path.join(src, 'lib/gtm.js'),
    '/app.js': path.join(src, 'app.js'),
    '/cookies.js': path.join(src, 'controllers/cookies.js'),
    '/members.js': path.join(src, 'controllers/members.js'),
    '/workshop/members': path.join(fixture, 'app.html'),
    '/exercise.js': path.join(fixture, 'exercise.js'),
    '/tag.js': path.join(fixture, 'tag.js')
  };
  const checkpoints = {};
  const scripts = [];
  const hits = [];
  let release;
  const delay = new Promise(resolve => { release = resolve; });
  let finish, fail;
  const result = new Promise((resolve, reject) => { finish = resolve; fail = reject; });
  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url, 'http://localhost');
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('Content-Security-Policy', "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; connect-src 'self'");
    if (url.pathname === '/collect' || url.pathname === '/result') {
      let body = '';
      for await (const chunk of req) body += chunk;
      if (url.pathname === '/collect') hits.push(JSON.parse(body));
      else finish(JSON.parse(body));
      res.end();
    } else if (url.pathname === '/checkpoint') {
      const phase = url.searchParams.get('name');
      checkpoints[phase] = { scripts: scripts.splice(0), hits: hits.splice(0) };
      res.end(JSON.stringify(checkpoints[phase]));
    } else if (url.pathname === '/release') {
      release();
      res.end();
    } else if (url.pathname === '/') {
      res.setHeader('Content-Type', 'text/html');
      res.end('<script src="/exercise.js"></script>');
    } else if (Object.hasOwn(assets, url.pathname)) {
      if (url.pathname === '/tag.js') {
        scripts.push(url.searchParams.get('tab'));
        if (url.searchParams.get('tab') === 'delayed') await delay;
      }
      res.setHeader('Content-Type', url.pathname.endsWith('.js') ? 'application/javascript' : 'text/html');
      res.end(fs.readFileSync(assets[url.pathname]));
    } else {
      res.writeHead(404).end();
    }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const tempRoot = fs.realpathSync(os.tmpdir());
  const profile = fs.mkdtempSync(path.join(tempRoot, 'fab-analytics-'));
  const chrome = spawn(process.env.CHROME_BIN || 'chromium', [
    '--headless', '--disable-gpu', '--no-first-run', '--disable-popup-blocking', '--disable-background-networking',
    '--disable-sync', '--disable-component-update', '--disable-extensions', '--no-proxy-server',
    '--host-resolver-rules=MAP lab.example.co.uk 127.0.0.1, MAP * ~NOTFOUND',
    '--user-data-dir=' + profile, 'http://lab.example.co.uk:' + server.address().port
  ], { windowsHide: true, stdio: 'ignore' });
  chrome.once('error', fail);
  chrome.once('exit', code => fail(new Error('Chrome exited with code ' + code)));
  const timer = setTimeout(() => fail(new Error('Timed out waiting for browser results')), 45000);
  try {
    const errors = await result;
    for (const [name, data] of Object.entries(checkpoints)) {
      t.diagnostic(name + ': ' + data.scripts.length + ' script requests, ' + data.hits.length + ' collection requests');
    }
    assert.deepEqual(errors, []);
  } finally {
    clearTimeout(timer);
    if (chrome.pid && chrome.exitCode === null) {
      const exited = new Promise(resolve => chrome.once('exit', resolve));
      chrome.kill();
      await exited;
    }
    release();
    server.closeAllConnections();
    await new Promise(resolve => server.close(resolve));
    assert.equal(path.dirname(fs.realpathSync(profile)), tempRoot);
    fs.rmSync(profile, { recursive: true, force: true, maxRetries: 6, retryDelay: 250 });
  }
});
