// FlexPass end-to-end run: real Chrome via puppeteer-core.
// Usage: node run-e2e.mjs            (full run incl. mutating steps)
//        NOMUT=1 node run-e2e.mjs    (screenshots only, no data changes)
import puppeteer from 'puppeteer-core';
import fs from 'node:fs';
import path from 'node:path';
import { execSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../../..');
const SHOTS = path.join(root, 'docs/screenshots');
const BASE = process.env.BASE || 'http://localhost:8791';
const MUT = process.env.NOMUT !== '1';
const cfg = JSON.parse(fs.readFileSync(path.join(here, '../puppeteer-config.json'), 'utf8'));
const accounts = Object.fromEntries(
  fs.readFileSync(path.join(root, 'docs/build/demo-accounts.local.md'), 'utf8')
    .split('\n').filter((l) => l.startsWith('| ') && !l.includes('---') && !l.includes('Username'))
    .map((l) => l.split('|').map((s) => s.trim())).map((c) => [c[1], c[3]]));
const qrCode = () => JSON.parse(execSync('npx supabase db query --remote --yes "select code from qr_settings"', { cwd: path.join(root, 'supabase') }).toString()).rows[0].code;

const results = [];
const issues = [];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const note = (scenario, ok, detail = '') => { results.push({ scenario, ok, detail }); console.log(ok ? 'PASS' : 'FAIL', scenario, '|', detail); };

const browser = await puppeteer.launch({ executablePath: cfg.executablePath, args: cfg.args, headless: true });

async function ctxPage(width = 1440, height = 900, mobile = false) {
  const ctx = await browser.createBrowserContext();
  const page = await ctx.newPage();
  await page.setViewport({ width, height, deviceScaleFactor: mobile ? 3 : 2, isMobile: mobile, hasTouch: mobile });
  page.__step = 'init';
  page.on('console', (m) => { if (['error', 'warning'].includes(m.type())) issues.push(`[${page.__step}] console.${m.type()}: ${m.text()}`); });
  page.on('pageerror', (e) => issues.push(`[${page.__step}] pageerror: ${e.message}`));
  page.on('requestfailed', (r) => { if (!/ERR_ABORTED/.test(r.failure()?.errorText ?? '')) issues.push(`[${page.__step}] requestfailed: ${r.url()} ${r.failure()?.errorText}`); });
  page.on('response', (r) => { if (r.status() >= 400) issues.push(`[${page.__step}] HTTP ${r.status()}: ${r.request().method()} ${r.url().slice(0, 140)}`); });
  page.on('dialog', async (d) => { console.log('  dialog:', d.type(), d.message().slice(0, 100)); await d.accept(); });
  return page;
}
async function go(page, step, url) {
  page.__step = step;
  await page.goto(BASE + url, { waitUntil: 'networkidle0' });
  await page.waitForFunction(() => { const y = document.getElementById('loading'); return !y || y.offsetParent === null || y.hidden; }, { timeout: 15000 }).catch(() => issues.push(`[${step}] loading never finished`));
  await sleep(600);
}
async function login(page, user) {
  page.__step = `login ${user}`;
  await page.goto(BASE + '/index.html', { waitUntil: 'networkidle0' });
  await page.type('#username', user);
  await page.type('#password', accounts[user]);
  await Promise.all([page.waitForNavigation({ waitUntil: 'networkidle0', timeout: 20000 }).catch(() => {}), page.click('#login-form button[type=submit]')]);
  await sleep(800);
  return page.url();
}
async function shot(page, name, full = false) {
  await page.screenshot({ path: path.join(SHOTS, `${name}.png`), fullPage: full });
  const txt = await page.evaluate(() => document.body.innerText);
  const bad = txt.match(/undefined|NaN|\[object|\bnull\b/g);
  if (bad) issues.push(`[${name}] suspicious text: ${[...new Set(bad)].join(',')}`);
  const tr = txt.match(/\S*[\u011f\u00fc\u015f\u0131\u00f6\u00e7\u011e\u00dc\u015e\u0130\u00d6\u00c7]\S*/g);
  if (tr) issues.push(`[${name}] Turkish chars in words: ${[...new Set(tr)].join(' ')}`);
  console.log('  shot', name);
}
const textOf = (page, sel) => page.$eval(sel, (e) => e.innerText).catch(() => '');
async function run(name, fn) { try { await fn(); } catch (e) { note(name, false, 'EXCEPTION ' + e.message.split('\n')[0]); } }

await run('S1 login page', async () => {
  const p = await ctxPage(); await go(p, 'login', '/index.html');
  await shot(p, '01-login');
  await p.type('#username', 'nobody.test'); await p.type('#password', 'wrong-pass-xx');
  await p.click('#login-form button[type=submit]');
  await p.waitForSelector('#message:not([hidden])', { timeout: 15000 }).catch(() => {});
  const m = await textOf(p, '#message');
  note('S1 login page + wrong credentials message', !!m && !/undefined/.test(m), m.replace(/\n/g, ' '));
  await p.close();
});

await run('S2 ayse', async () => {
  const p = await ctxPage();
  const u = await login(p, 'ayse.member');
  note('S2a ayse login (no consent/password redirect)', /home/.test(u), u);
  await go(p, 'home', '/home.html'); await shot(p, '02-home', true);
  await go(p, 'classes', '/classes.html'); await shot(p, '03-classes-calendar');

  if (MUT) {
    p.__step = 'book-open';
    // Pick the first open, unbooked, upcoming block (class ids are random per project, so no hard-coded id).
    const OPEN = '.block:not(.mine):not(.pending):not(.full):not(.passed)';
    let openKey = await p.$eval(OPEN, (b) => b.dataset.session).catch(() => null);
    if (!openKey) { await p.click('[data-term="next"]'); await sleep(1500); openKey = await p.$eval(OPEN, (b) => b.dataset.session).catch(() => null); }
    await p.click(`[data-session="${openKey}"]`);
    await p.waitForSelector('#session-dialog[open]');
    await sleep(300);
    const okBtn = await p.$('#sd-buttons button[data-action="single"]');
    if (!okBtn) note('S2b booking request on open class', false, 'no button: ' + await textOf(p, '#sd-buttons'));
    else {
      await okBtn.click(); await sleep(2500);
      const notification = await p.evaluate(() => document.body.innerText.match(/Request sent[^\n]*/)?.[0] ?? '');
      const msg = await textOf(p, '#sd-message');
      note('S2b booking request on open class', !!notification, notification || msg);
    }
  }
  // Ayse already holds a seat in the full Wed 18:00 Reformer (see demo_seed), so the waitlist offer is shown to another member.
  const wp = await ctxPage();
  let done = false;
  for (const who of ['deniz.member']) {
    if (done) break;
    await wp.goto(BASE + '/index.html'); await wp.evaluate(() => localStorage.clear());
    await login(wp, who);
    await go(wp, 'waitlist-' + who, '/classes.html');
    await wp.click('[data-term="next"]'); await sleep(1500);
    const bl = await wp.$$eval('.block', (bs) => bs.map((b) => ({ k: b.dataset.session, c: b.className, term: b.innerText.replace(/\n/g, ' | ') })));
    const full = bl.find((b) => /Reformer/.test(b.term) && /full/.test(b.c) && /2026-12-09/.test(b.k));
    if (!full) continue;
    await wp.click(`[data-session="${full.k}"]`);
    await wp.waitForSelector('#session-dialog[open]'); await sleep(400);
    await shot(wp, '04-booking-full-waitlist');
    let btn = await wp.$('#sd-buttons button[data-action="waitlist-join"]');
    const first = btn ? 'join' : (await wp.$('#sd-buttons button[data-action="waitlist-leave"]')) ? 'leave' : 'none';
    if (MUT && first === 'leave') {
      // already waitlisted in the seed: leave, then join again
      await wp.click('#sd-buttons button[data-action="waitlist-leave"]'); await sleep(2500);
      await wp.click(`[data-session="${full.k}"]`); await wp.waitForSelector('#session-dialog[open]'); await sleep(400);
      btn = await wp.$('#sd-buttons button[data-action="waitlist-join"]');
    }
    if (MUT && btn) {
      await btn.click(); await sleep(2500);
      const w = await wp.evaluate(() => document.body.innerText.match(/waitlist at position[^\n]*/)?.[0] ?? '');
      note('S2c full class waitlist join (' + who + ')', !!w, w || await textOf(wp, '#sd-message'));
    } else note('S2c full class waitlist offer (' + who + ')', first !== 'none', `${full.term} state=${first}`);
    done = true;
  }
  if (!done) note('S2c full class waitlist', false, 'no member could see a joinable full class');
  await wp.close();
  await go(p, 'membership', '/my-membership.html'); await shot(p, '05-my-membership', true);
  const mt = await textOf(p, 'main');
  note('S2d My Membership content', /Unlimited|Pack|credit|plan/i.test(mt) && !/undefined|NaN/.test(mt), mt.replace(/\n+/g, ' ').slice(0, 160));
  await go(p, 'checkin', '/check-in.html'); await shot(p, '06-checkin-qr');
  if (MUT) {
    await p.type('#code', qrCode()); await p.click('#submit'); await sleep(3000);
    const r = await textOf(p, '#result');
    note('S2e check-in with 6-digit code', r.length > 0 && !/undefined/.test(r), r.replace(/\n/g, ' '));
  }
  await go(p, 'attendance', '/my-attendance.html'); await shot(p, '07-my-attendance', true);
  await p.close();
});

await run('S3 mert', async () => {
  const p = await ctxPage();
  const u = await login(p, 'mert.member');
  note('S3a mert login', /home/.test(u), u);
  await go(p, 'penalties', '/my-penalty-points.html'); await shot(p, '08-penalties-appeal', true);
  const term = await textOf(p, 'main');
  note('S3b Penalties page (no-show + pending appeal)', /no.?show/i.test(term) && /pending|waiting|review/i.test(term), term.replace(/\n+/g, ' ').slice(0, 220));
  await p.close();
});

await run('S4 admin', async () => {
  const p = await ctxPage();
  const u = await login(p, 'admin.demo');
  note('S4a admin login', /home|dashboard/.test(u), u);
  await go(p, 'dash', '/admin/dashboard.html'); await shot(p, '09-admin-dashboard', true);
  await go(p, 'plans', '/admin/plans.html'); await shot(p, '10-admin-plans', true);
  const n = (await p.$$('#plan-list > li')).length;
  note('S4b plans listed', n >= 3, String(n));
  await go(p, 'members', '/admin/members.html');
  const btn = await p.$('button[data-action="membership"]');
  if (!btn) note('S4c member membership dialog', false, 'no Membership button');
  else {
    await btn.click(); await p.waitForSelector('#membership-dialog[open]');
    await p.waitForFunction(() => !/Loading/i.test(document.getElementById('membership-current').innerText) && document.getElementById('membership-current').innerText.trim().length > 0, { timeout: 15000 }).catch(() => issues.push('[members] membership dialog stayed loading'));
    await sleep(500);
    await shot(p, '11-admin-member-membership');
    note('S4c member membership dialog', true, (await textOf(p, '#membership-current')).replace(/\n/g, ' ').slice(0, 120));
  }
  await go(p, 'settings', '/admin/settings.html');
  await p.evaluate(() => document.querySelectorAll('details').forEach((d) => (d.open = d.querySelector('#facility-form') !== null)));
  await sleep(300);
  await p.evaluate(() => window.scrollTo(0, 0));
  await shot(p, '12-admin-settings-facility');
  note('S4d settings facility + class types', /Facility name/i.test(await textOf(p, 'main')), '');
  await p.evaluate(() => { document.getElementById('qr-section').open = true; });
  await sleep(2000);
  await p.evaluate(() => { document.getElementById('poster').scrollIntoView({ block: 'start' }); window.scrollBy(0, -130); });
  await sleep(500);
  await shot(p, '14-qr-poster');
  const qrOk = await p.evaluate(() => !!document.querySelector('#qr svg') && /^[A-Z0-9]{6}$/.test(document.getElementById('code').innerText.trim()));
  note('S4e QR poster renders QR + 6-char code', qrOk, await textOf(p, '#code'));
  await p.close();
});

await run('S5 coach', async () => {
  const p = await ctxPage();
  const u = await login(p, 'coach.demo');
  note('S5a coach login', /home|approvals/.test(u), u);
  await go(p, 'approvals', '/management/approvals.html');
  await shot(p, '13-instructor-approvals', true);
  if (MUT) {
    const b = await p.$('#request-list button[data-approve="1"]');
    if (!b) note('S5b approve pending booking', false, 'no pending request: ' + (await textOf(p, '#request-list')).slice(0, 100));
    else {
      const before = (await p.$$('#request-list button[data-approve="1"]')).length;
      await b.click(); await sleep(2500);
      const after = (await p.$$('#request-list button[data-approve="1"]')).length;
      note('S5b approve pending booking', after === before - 1, `${before} -> ${after}`);
    }
  }
  await p.close();
});

await run('S6 mobile', async () => {
  const p = await ctxPage(390, 844, true);
  await login(p, 'ayse.member');
  await go(p, 'm-home', '/home.html'); await shot(p, '15-mobile-390');
  const ov1 = await p.evaluate(() => document.documentElement.scrollWidth > innerWidth);
  await go(p, 'm-membership', '/my-membership.html');
  await p.screenshot({ path: path.join(SHOTS, '15b-mobile-membership.png') });
  const ov2 = await p.evaluate(() => document.documentElement.scrollWidth > innerWidth);
  note('S6 mobile 390 no horizontal overflow', !ov1 && !ov2, `home=${ov1} membership=${ov2}`);
  await p.close();
});

await browser.close();
fs.writeFileSync(path.join(here, 'issues.log'), issues.join('\n'));
console.log('\nRESULTS: ' + results.filter((r) => r.ok).length + '/' + results.length);
console.log('ISSUES:\n' + issues.join('\n'));
