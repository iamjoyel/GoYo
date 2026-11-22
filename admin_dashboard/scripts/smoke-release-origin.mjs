// Smoke test for a packaged admin dashboard: serve the unzipped bundle, open
// its login screen in headless Chrome, submit an email, and check where the
// login request goes. Every request that leaves the local server is blocked,
// so no login code is ever sent. cd.yml runs this on the release ZIP.
//
// Usage:
//   node smoke-release-origin.mjs <unzipped-dist-dir> [expected-api-host]
// Env:
//   CHROME_PATH    Chrome or Chromium binary (required)
//   PUPPETEER_DIR  directory whose node_modules holds puppeteer-core
//                  (default: the current directory)
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { createRequire } from 'node:module';

const dist = path.resolve(process.argv[2] ?? '');
const expectedHost = process.argv[3] ?? 'api.goyonders.com';
const chrome = process.env.CHROME_PATH;
// A reserved TLD: even if a request slipped through, no mailbox exists.
const PROBE_EMAIL = 'release-smoke@example.invalid';

function fail(message) {
  console.error(`smoke-release-origin: ${message}`);
  process.exit(1);
}

if (!process.argv[2] || !fs.existsSync(path.join(dist, 'index.html'))) {
  fail(`no index.html in "${dist}"`);
}
if (!chrome || !fs.existsSync(chrome)) fail(`CHROME_PATH "${chrome ?? ''}" is not a file`);

const requireFrom = createRequire(path.join(path.resolve(process.env.PUPPETEER_DIR ?? '.'), 'noop.js'));
const puppeteer = requireFrom('puppeteer-core');

const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.json': 'application/json' };
// Static server with the single-page fallback wrangler.jsonc gives the live panel.
const server = http.createServer((req, res) => {
  let file = path.join(dist, decodeURIComponent(new URL(req.url, 'http://local').pathname));
  if (!file.startsWith(dist) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
    file = path.join(dist, 'index.html');
  }
  res.writeHead(200, { 'content-type': TYPES[path.extname(file)] ?? 'application/octet-stream' });
  fs.createReadStream(file).pipe(res);
});
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const local = `127.0.0.1:${server.address().port}`;

// Ubuntu 24.04 runners block Chrome's user-namespace sandbox; the page is our own bundle.
const browser = await puppeteer.launch({ executablePath: chrome, headless: true, args: ['--no-sandbox'] });
let firstApi = null;
const blocked = [];
try {
  const page = await browser.newPage();
  await page.setRequestInterception(true);
  page.on('request', request => {
    const url = new URL(request.url());
    if (url.host === local || url.protocol === 'data:' || url.protocol === 'blob:') {
      request.continue();
      return;
    }
    blocked.push(url.href);
    if (!firstApi && url.pathname.startsWith('/api/')) firstApi = url;
    request.abort('blockedbyclient');
  });

  await page.goto(`http://${local}/`, { waitUntil: 'domcontentloaded' });
  await page.waitForSelector('#email', { timeout: 20000 });
  await page.type('#email', PROBE_EMAIL);
  await page.keyboard.press('Enter');
  const deadline = Date.now() + 15000;
  while (!firstApi && Date.now() < deadline) await new Promise(r => setTimeout(r, 100));
} finally {
  await browser.close();
  server.close();
}

if (!firstApi) fail(`the login screen sent no API request (blocked: ${blocked.join(', ') || 'none'})`);
console.log(`first API request: ${firstApi.href} (blocked, nothing sent)`);
if (firstApi.protocol !== 'https:' || firstApi.host !== expectedHost) {
  fail(`login goes to ${firstApi.origin}, expected https://${expectedHost}`);
}
if (firstApi.pathname !== '/api/auth/request-code') {
  fail(`first API request was ${firstApi.pathname}, expected /api/auth/request-code`);
}
const local8000 = blocked.filter(u => /^https?:\/\/(localhost|127\.0\.0\.1):8000\//.test(u));
if (local8000.length) fail(`the bundle called the local dev backend: ${local8000.join(', ')}`);
console.log(`ok: the packaged login screen talks to https://${expectedHost}`);
