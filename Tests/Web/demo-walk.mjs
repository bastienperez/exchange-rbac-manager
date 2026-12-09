// Playwright walk of the web UI in demo mode.
// Starts the server with -Demo, visits the 11 views, takes light-theme screenshots,
// runs a write preview, checks a server-side guard and the visualizer, and fails on
// any console error.
//
// Usage: node Tests/Web/demo-walk.mjs [outputDir]
// Needs pwsh 7.2+ and the playwright package. PLAYWRIGHT_PATH may point to it, and
// PLAYWRIGHT_CHROMIUM to a Chromium binary when the cached one has another version.

import { spawn } from 'node:child_process';
import { mkdirSync, readFileSync, existsSync, rmSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join, dirname, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const { chromium } = require(process.env.PLAYWRIGHT_PATH || 'playwright');

const here = dirname(fileURLToPath(import.meta.url));
const repo = resolve(here, '..', '..');
const out = resolve(process.argv[2] || join(repo, 'Tests', 'Web', 'screenshots'));
mkdirSync(out, { recursive: true });
const info = join(tmpdir(), `rbac-demo-${process.pid}.json`);
if (existsSync(info)) rmSync(info);

const launcher = `Get-ChildItem '${repo}/Private/*.ps1','${repo}/Public/*.ps1' | ForEach-Object { . $_.FullName }; Start-RBACWebServer -NoBrowser -Demo -InfoFile '${info}'`;
const server = spawn('pwsh', ['-NoProfile', '-Command', launcher], { stdio: ['ignore', 'pipe', 'pipe'] });
let serverLog = '';
server.stdout.on('data', (d) => { serverLog += d; });
server.stderr.on('data', (d) => { serverLog += d; });

const failures = [];
const consoleErrors = [];
const check = (cond, msg) => { if (!cond) failures.push(msg); };

async function waitForInfo() {
  for (let i = 0; i < 160; i++) {
    if (existsSync(info)) {
      try { return JSON.parse(readFileSync(info, 'utf8')); } catch { /* partial write */ }
    }
    await new Promise((r) => setTimeout(r, 250));
  }
  throw new Error('The demo server did not start.\n' + serverLog);
}

const VIEWS = [
  ['RoleGroups', 'Role Groups'], ['Roles', 'Roles'], ['Assignments', 'Role Assignments'], ['Applications', 'Applications'],
  ['Scopes', 'Scopes'], ['UserRights', 'User Rights'], ['Commands', 'Command Lookup'], ['MyCmdlets', 'My Cmdlets'],
  ['Visualizer', 'RBAC Visualizer'], ['Drift', 'Drift'], ['Audit', 'Audit Log']
];

let browser;
try {
  const { url } = await waitForInfo();
  const executablePath = process.env.PLAYWRIGHT_CHROMIUM || undefined;
  browser = await chromium.launch({ executablePath });
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: 'light', acceptDownloads: true });
  const page = await context.newPage();
  page.on('console', (m) => { if (m.type() === 'error') consoleErrors.push(m.text()); });
  page.on('pageerror', (e) => consoleErrors.push(String(e)));

  await page.goto(url);
  await page.waitForSelector('#app:not([hidden])', { timeout: 15000 });
  check(!page.url().includes('code='), 'The launch code is still in the address bar.');
  await page.waitForSelector('.grid tbody tr');

  const rowsOf = () => page.locator('.grid tbody tr').count();
  const idle = () => page.waitForSelector('#loading', { state: 'hidden', timeout: 60000 });

  for (const [i, [key, label]] of VIEWS.entries()) {
    await page.click(`.nav-item[data-view="${key}"]`);
    await idle();
    if (key === 'UserRights') {
      await page.fill('#search', 'isaiah.langer@contoso.com');
      await page.press('#search', 'Enter');
      await idle();
    }
    if (key === 'Commands') {
      await page.fill('#search', 'set-mailb');
      await page.waitForSelector('#suggest:not([hidden]) li');
      await page.press('#search', 'ArrowDown');
      await page.press('#search', 'Enter');
      await idle();
    }
    if (key === 'Visualizer') {
      await page.waitForSelector('.viz-node');
      check((await page.locator('.viz-node').count()) > 3, 'Visualizer drew too few nodes.');
    } else {
      await page.waitForTimeout(100);
      check((await rowsOf()) > 0, `${label}: no row.`);
    }
    const title = await page.textContent('#view-title');
    check(title.startsWith(label), `${label}: title is "${title}".`);
    await page.screenshot({ path: join(out, `${String(i + 1).padStart(2, '0')}-${key}.png`) });
  }

  // Live filter, chip, details panel with the role cmdlets.
  await page.click('.nav-item[data-view="Roles"]');
  await idle();
  await page.click('.chip:has-text("Custom")');
  await page.fill('#search', 'contoso');
  await page.waitForTimeout(500);
  check((await rowsOf()) === 3, `Roles filter: expected 3 custom contoso roles, got ${await rowsOf()}.`);
  await page.click('.grid tbody tr >> nth=0');
  await page.waitForSelector('.insp-section');
  await page.screenshot({ path: join(out, '12-Roles-details.png') });

  // Write flow: edit a custom role, preview, run.
  await page.click('#actionbar button:has-text("Edit")');
  await page.waitForSelector('.modal');
  await page.fill('.modal input[list]:not([readonly])', 'Get-MailboxPermission');
  await page.click('.modal button:has-text("Add")');
  await page.click('.modal button:has-text("Review")');
  await page.waitForSelector('.modal .preview');
  const preview = await page.textContent('.modal .preview');
  check(preview.includes('Add-ManagementRoleEntry'), `Role edit preview: ${preview}`);
  await page.screenshot({ path: join(out, '13-Preview.png') });
  await page.click('.modal button:has-text("Run cmdlet")');
  await idle();
  const editStatus = await page.textContent('#status-text');
  check(editStatus.includes('done'), `Role edit did not report done: ${editStatus}`);

  // Built-in objects are refused server side.
  await page.click('.chip:has-text("Built-in")');
  await page.fill('#search', '');
  await page.waitForTimeout(500);
  await page.click('.grid tbody tr >> nth=0');
  await page.click('#actionbar button:has-text("Delete")');
  await page.click('.modal button:has-text("Continue")');
  await idle();
  await page.waitForTimeout(200);
  check((await page.textContent('#status-text')).includes('cannot be edited or deleted'), 'Built-in role delete was not refused.');

  // Scope members in the visualizer.
  await page.click('.nav-item[data-view="Assignments"]');
  await idle();
  await page.fill('#search', 'Contoso Sales Helpdesk');
  await page.waitForTimeout(500);
  await page.click('.grid tbody tr >> nth=0');
  await page.click('#actionbar button:has-text("Visualize")');
  await idle();
  await page.click('#tools button:has-text("Scope members")');
  await idle();
  await page.waitForSelector('.viz-node[aria-label^="RECIPIENTS"]');
  await page.click('.viz-node[aria-label^="ASSIGNMENT"]');
  await page.screenshot({ path: join(out, '14-Visualizer-members.png') });

  const [dl] = await Promise.all([page.waitForEvent('download'), page.click('#tools button:has-text("Export PNG")')]);
  check(/\.png$/.test(dl.suggestedFilename()), 'PNG export did not download.');

  // The session is single use and the API needs the token.
  const replay = await page.evaluate(async () => (await fetch('/api/session', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{"code":"x"}' })).status);
  check(replay === 401, `Session replay returned ${replay}.`);
  const noToken = await page.evaluate(async () => (await fetch('/api/rolegroups')).status);
  check(noToken === 401, `API without token returned ${noToken}.`);

  // Chrome logs every non-2xx fetch as a console error. The walk triggers exactly
  // three on purpose: the built-in delete refusal (409) and the two 401 checks.
  const expected = consoleErrors.filter((e) => /Failed to load resource: .* (401 \(Unauthorized\)|409 \(Conflict\))/.test(e));
  check(expected.length <= 3, `Unexpected refused requests:\n${expected.join('\n')}`);
  const real = consoleErrors.filter((e) => !expected.includes(e));
  check(real.length === 0, `Console errors:\n${real.join('\n')}`);
} catch (e) {
  failures.push(String((e && e.stack) || e));
} finally {
  if (browser) await browser.close();
  server.kill();
}

console.log(`Screenshots: ${out}`);
if (failures.length) {
  console.log('FAILED');
  for (const f of failures) console.log(' - ' + f);
  process.exit(1);
}
console.log('PASSED: 11 views, filter, details, write preview, guard, visualizer, export, no console error.');
