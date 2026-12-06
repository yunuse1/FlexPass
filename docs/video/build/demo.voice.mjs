// Records the live demo clips against the running app (BASE, default http://localhost:8000 -> public/, backed by the live Supabase project).
// MUTATES live demo data (booking request, approval, plan assignment). Re-run supabase/setup/demo_seed.sql afterwards.
import fs from 'node:fs';
import path from 'node:path';
import { OUT, newPage, closeAll, sleep, go, login, hclick, htype, moveTo, elCenter, record, ffwd } from './lib.mjs';

const only = process.argv.slice(2);
const want = (n) => !only.length || only.includes(n);
const t0 = Date.now();
const log = (...a) => console.log(((Date.now() - t0) / 1000).toFixed(1).padStart(6), ...a);

async function navClick(page, text, pause = 900) {
  const h = await page.waitForFunction((term) => [...document.querySelectorAll('#top-menu a')].find((a) => a.innerText.trim().includes(term) && a.offsetParent !== null), { timeout: 15000 }, text);
  await hclick(page, h.asElement(), { pause: 100 });
  await ffwd(page, async () => {
    await page.waitForNetworkIdle({ idleTime: 400, timeout: 15000 }).catch(() => {});
    await page.waitForFunction(() => { const y = document.getElementById('loading'); return !y || y.offsetParent === null || y.hidden; }, { timeout: 15000 }).catch(() => {});
  });
  await sleep(pause);
}
async function drift(page, x, y, ms = 800) { await moveTo(page, x, y, Math.round(ms / 20)); }
async function settleLoading(page) {
  await page.waitForFunction(() => { const y = document.getElementById('loading'); return !y || y.offsetParent === null || y.hidden; }, { timeout: 15000 }).catch(() => {});
}

// ---------- member (Ayse) ----------
const m = await newPage();
if (want('s03_member')) {
  await record(m, 's03_member', async () => {
    await login(m, 'ayse.member');
    log('s03 logged in', m.url());
    await navClick(m, 'Classes', 700);
    await sleep(900);
    const block = await m.evaluateHandle(() => [...document.querySelectorAll('.block')].find((b) => /10:30/.test(b.innerText) && /Reformer/.test(b.innerText) && !b.classList.contains('passed')));
    if (!block.asElement()) throw new Error('Friday Reformer block not found');
    await hclick(m, block.asElement(), { pause: 900 });
    await m.waitForSelector('#session-dialog[open]'); await sleep(900);
    await hclick(m, '#sd-buttons button[data-action="single"]', { pause: 2600 });
    log('s03 booking requested:', (await m.$eval('#sd-message', (e) => e.innerText).catch(() => '')).slice(0, 80));
  });
} else { await login(m, 'ayse.member'); }

if (want('s04_membership')) {
  await record(m, 's04_membership', async () => {
    await m.keyboard.press('Escape'); await sleep(300);
    await navClick(m, 'My Membership', 1500);
    await m.evaluate(() => window.scrollTo({ top: 0 }));
    await drift(m, 900, 420, 600);
    await sleep(1500);
    await m.evaluate(() => window.scrollTo({ top: 420, behavior: 'smooth' })); await sleep(1800);
    log('s04 done');
  });
}
await m.evaluate(() => 0).catch(() => {});

// ---------- instructor (coach) ----------
if (want('s05_approve')) {
  const c = await newPage();
  await login(c, 'coach.demo');
  await record(c, 's05_approve', async () => {
    await navClick(c, 'Approvals', 1200);
    const li = await c.evaluateHandle(() => [...document.querySelectorAll('#request-list > li')].find((l) => /Ay.e Demir/.test(l.innerText) && /Reformer/.test(l.innerText)));
    if (!li.asElement()) throw new Error('Ayse request not in approvals');
    const { x, y } = await elCenter(c, li.asElement());
    await drift(c, x, y, 700); await sleep(900);
    const btn = await li.asElement().$('button[data-approve="1"]');
    await hclick(c, btn, { pause: 2400 });
    log('s05 approved');
  });
  await c.close();
}

// ---------- admin ----------
let a;
if (want('s06_dashboard') || want('s07_assign') || want('s08_checkin')) { a = await newPage(); await login(a, 'admin.demo'); }
if (want('s06_dashboard')) {
  await record(a, 's06_dashboard', async () => {
    await navClick(a, 'Dashboard', 1400);
    await drift(a, 520, 330, 700); await sleep(1500);
    await drift(a, 1250, 330, 900); await sleep(1500);
    await drift(a, 800, 640, 700); await sleep(1200);
    await navClick(a, 'Plans', 1500);
    await drift(a, 700, 500, 700); await sleep(2200);
    log('s06 done');
  });
}
if (want('s07_assign')) {
  await record(a, 's07_assign', async () => {
    await navClick(a, 'Members', 600);
    await a.evaluate(() => { document.documentElement.style.zoom = 1.1; window.__fpZ = 1.1; });
    await sleep(500);
    const li = await a.evaluateHandle(() => [...document.querySelectorAll('li')].find((l) => /zeynep\.member/.test(l.innerText) && l.querySelector('button[data-action="membership"]')));
    const b = await li.asElement().$('button[data-action="membership"]');
    await hclick(a, b, { pause: 300 });
    await a.waitForSelector('#membership-dialog[open]');
    await ffwd(a, () => a.waitForFunction(() => /Active|Expired|Frozen|No membership/.test(document.getElementById('membership-current').innerText), { timeout: 15000 }));
    await sleep(1200);
    const { x, y } = await elCenter(a, '#asg-plan'); await moveTo(a, x, y, 20); await sleep(300);
    const pid = await a.$$eval('#asg-plan option', (os) => os.find((o) => /8-Class Pack/.test(o.textContent)).value);
    await a.select('#asg-plan', pid); await sleep(900);
    await a.select('#asg-method', 'card').catch(async () => { await a.select('#asg-method', 'Card'); });
    await sleep(900);
    await hclick(a, '#assign-button', { pause: 1200 });
    await a.evaluate(() => document.getElementById('membership-current').scrollIntoView({ block: 'center', behavior: 'smooth' }));
    await sleep(2200);
    log('s07 assigned:', (await a.$eval('#membership-message', (e) => e.innerText).catch(() => '')).slice(0, 60));
  });
  await a.keyboard.press('Escape');
}
if (want('s08_checkin')) {
  await go(a, '/admin/settings.html', 600);
  await record(a, 's08a_poster', async () => {
    await hclick(a, '#qr-section summary', { pause: 1800 });
    await a.evaluate(() => { document.getElementById('poster').scrollIntoView({ block: 'center', behavior: 'smooth' }); });
    await sleep(2800);
  });
  const mem = await newPage();
  await login(mem, 'ayse.member');
  await go(mem, '/home.html', 500);
  await record(mem, 's08b_checkin', async () => {
    await hclick(mem, 'a[href*="attendance-ver"]', { pause: 1200 });
    await sleep(2200);
  });
  await mem.close();
}
if (want('s09_mobile')) {
  const mo = await newPage(390, 844, true, 1);
  await login(mo, 'ayse.member');
  await go(mo, '/home.html', 500);
  await record(mo, 's09_mobile', async () => {
    await sleep(1200);
    await mo.evaluate(() => window.scrollTo({ top: 380, behavior: 'smooth' })); await sleep(1800);
    await mo.evaluate(() => window.scrollTo({ top: 0, behavior: 'smooth' })); await sleep(900);
    await go(mo, '/my-membership.html', 1300);
    await mo.evaluate(() => window.scrollTo({ top: 300, behavior: 'smooth' })); await sleep(1800);
    const ov = await mo.evaluate(() => document.documentElement.scrollWidth > innerWidth);
    log('s09 horizontal overflow:', ov);
  });
  await mo.close();
}
await closeAll();
log('done');
