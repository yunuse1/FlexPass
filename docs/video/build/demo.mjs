// v2 (silent, 1920x1080, captions logged to out/raw/*.caps.json). Records the live demo clips against the running app (BASE, default http://localhost:8000 -> public/, backed by the live Supabase project).
// MUTATES live demo data (booking request, approval, plan assignment, freeze, facility settings). Re-run supabase/setup/demo_seed.sql afterwards and verify.
import fs from 'node:fs';
import path from 'node:path';
import { OUT, newPage, closeAll, sleep, go, login, hclick, htype, moveTo, elCenter, record, ffwd, cap } from './lib.mjs';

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



// recording-only layout tweak: slide an open dialog to the right so the lower-left caption card never covers it
async function shiftDialog(page, sel, px = 300) { await page.evaluate((q, v) => { const d = document.querySelector(q); if (d) d.style.transform = `translateX(${v}px)`; }, sel, px); await sleep(250); }
async function zoomTo(page, z) { await page.evaluate((v) => { document.documentElement.style.zoom = v; window.__fpZ = v; }, z); await sleep(350); }
async function nextWeek(page) {
  const b = await page.evaluateHandle(() => [...document.querySelectorAll('button')].find((x) => x.innerText.trim() === '›'));
  await hclick(page, b.asElement(), { pause: 200 });
  await ffwd(page, () => page.waitForNetworkIdle({ idleTime: 500, timeout: 15000 }).catch(() => {}));
  await sleep(700);
}
const findBlock = (page, hhmm, name, extra = '') => page.evaluateHandle((h, n, x) => [...document.querySelectorAll('.block')].find((b) => b.innerText.includes(h) && b.innerText.includes(n) && !b.classList.contains('passed') && (x === 'free' ? !b.classList.contains('mine') : true)), hhmm, name, extra);
const today = () => new Date().toISOString().slice(0, 10);
const plusDays = (n) => new Date(Date.now() + n * 864e5).toISOString().slice(0, 10);

// ---------- member (Ayse): sign-in, calendar with every class type, booking request, My Membership ----------
if (want('v_member')) {
  const m = await newPage();
  await record(m, 'v_member', async () => {
    cap(m, 'Member signs in', 'Username and password; the password stays masked');
    await login(m, 'ayse.member');
    log('member logged in', m.url());
    await sleep(600);
    cap(m, 'Any class type', 'Yoga, pilates, HIIT, reformer: one calendar, live capacity');
    await navClick(m, 'Classes', 500);
    await zoomTo(m, 1.0);
    await nextWeek(m);
    await m.evaluate(() => window.scrollTo({ top: 560, behavior: 'smooth' })); await sleep(2600);
    cap(m, 'Pick a class', 'An upcoming class opens its booking window');
    await zoomTo(m, 1.3);
    const block = await findBlock(m, '18:00', 'Pilates Mat', 'free');
    if (!block.asElement()) throw new Error('18:00 Pilates Mat block not found');
    await hclick(m, block.asElement(), { pause: 400 });
    await m.waitForSelector('#session-dialog[open]'); await shiftDialog(m, '#session-dialog'); await sleep(2300);
    cap(m, 'Send a booking request', 'The request now waits for instructor approval');
    await zoomTo(m, 1.6);
    await sleep(900);
    await hclick(m, '#sd-buttons button[data-action="single"]', { pause: 2600 });
    log('booking requested:', (await m.$eval('#sd-message', (e) => e.innerText).catch(() => '')).slice(0, 80));
    await m.keyboard.press('Escape'); await sleep(300);
    cap(m, 'My Membership', 'Plan, validity dates, remaining credits and every payment');
    await navClick(m, 'My Membership', 900);
    await m.evaluate(() => window.scrollTo({ top: 0 }));
    await drift(m, 900, 420, 500);
    await sleep(1400);
    await m.evaluate(() => window.scrollTo({ top: 420, behavior: 'smooth' })); await sleep(2600);
  });
  await m.close().catch(() => {});
}

// ---------- waitlist (Deniz is #1 on the full Wed 18:00 Reformer) ----------
if (want('v_waitlist')) {
  const d = await newPage(); await login(d, 'deniz.member');
  await go(d, '/classes.html', 500);
  await record(d, 'v_waitlist', async () => {
    cap(d, 'Waitlist for full classes', 'A full class shows the position on its waitlist');
    await zoomTo(d, 1.0);
    await nextWeek(d);
    await d.evaluate(() => window.scrollTo({ top: 560, behavior: 'smooth' })); await sleep(900);
    const block = await d.evaluateHandle(() => [...document.querySelectorAll('.block')].find((b) => /18:00/.test(b.innerText) && /Reformer/.test(b.innerText)));
    if (!block.asElement()) throw new Error('Reformer 18:00 block missing');
    await zoomTo(d, 1.3);
    await hclick(d, block.asElement(), { pause: 400 });
    await d.waitForSelector('#session-dialog[open]'); await shiftDialog(d, '#session-dialog'); await zoomTo(d, 1.6); await sleep(900);
    const { x, y } = await elCenter(d, '#sd-buttons button'); await drift(d, x, y, 500); await sleep(2800);
    await d.keyboard.press('Escape');
  });
  await d.close();
}

// ---------- membership freeze (admin freezes Mert) ----------
if (want('v_freeze')) {
  const a = await newPage(); await login(a, 'admin.demo');
  await go(a, '/admin/members.html', 500);
  await record(a, 'v_freeze', async () => {
    cap(a, 'Freeze a membership', "Pick the dates in the member's Membership dialog");
    const li = await a.evaluateHandle(() => [...document.querySelectorAll('li')].find((l) => /mert\.member/.test(l.innerText) && l.querySelector('button[data-action="membership"]')));
    const b = await li.asElement().$('button[data-action="membership"]');
    await hclick(a, b, { pause: 300 });
    await a.waitForSelector('#membership-dialog[open]'); await shiftDialog(a, '#membership-dialog'); await zoomTo(a, 1.6);
    await ffwd(a, () => a.waitForFunction(() => /Active|Expired|Frozen|No membership/.test(document.getElementById('membership-current').innerText), { timeout: 15000 }));
    await sleep(300);
    await a.evaluate(() => document.getElementById('freeze-section').scrollIntoView({ block: 'center', behavior: 'smooth' }));
    await sleep(1500);
    await a.evaluate((f, u) => { const F = document.getElementById('freeze-form'); F.from.value = f; F.until.value = u; for (const el of [F.from, F.until]) for (const term of ['input', 'change']) el.dispatchEvent(new Event(term, { bubbles: true })); }, today(), plusDays(6));
    await sleep(2200);
    cap(a, 'Frozen for a set period', 'Status and freeze dates show in the dialog');
    await hclick(a, '#freeze-button', { pause: 300 });
    await ffwd(a, () => a.waitForFunction(() => /Frozen/.test(document.getElementById('membership-current').innerText), { timeout: 15000 }).catch(() => {}));
    await a.evaluate(() => document.getElementById('membership-current').scrollIntoView({ block: 'center', behavior: 'smooth' }));
    await sleep(3000);
    log('freeze:', (await a.$eval('#membership-message', (e) => e.innerText).catch(() => '')).slice(0, 60));
    await a.keyboard.press('Escape');
  });
  await a.close();
}

// ---------- penalty points (Mert: a no-show and an appeal) ----------
if (want('v_penalty')) {
  const p = await newPage(); await login(p, 'mert.member');
  await go(p, '/home.html', 500);
  await record(p, 'v_penalty', async () => {
    cap(p, 'Penalty points', 'No-shows and late arrivals add points; members can appeal');
    await navClick(p, 'My penalty points', 700);
    await zoomTo(p, 1.0);
    await drift(p, 1100, 420, 500); await sleep(2200);
    await p.evaluate(() => window.scrollTo({ top: 120, behavior: 'smooth' })); await sleep(2400);
  });
  await p.close();
}

// ---------- instructor (coach) ----------
if (want('v_approve')) {
  const c = await newPage();
  await login(c, 'coach.demo');
  await record(c, 'v_approve', async () => {
    cap(c, 'Instructor: Approvals', 'New booking requests wait in one list');
    await navClick(c, 'Approvals', 900);
    const li = await c.evaluateHandle(() => [...document.querySelectorAll('#request-list > li')].find((l) => /Ay.e Demir/.test(l.innerText) && /Pilates/.test(l.innerText)));
    if (!li.asElement()) throw new Error('Ayse request not in approvals');
    await zoomTo(c, 1.6);
    const { x, y } = await elCenter(c, li.asElement());
    await drift(c, x, y, 600); await sleep(1900);
    cap(c, 'One-click approval', "The member's place is confirmed");
    const btn = await li.asElement().$('button[data-approve="1"]');
    await hclick(c, btn, { pause: 3200 });
    log('approved');
  });
  await c.close();
}

// ---------- admin ----------
if (want('v_admin')) {
  const a = await newPage(); await login(a, 'admin.demo');
  await record(a, 'v_admin', async () => {
    cap(a, 'Admin dashboard', 'Active members, monthly revenue, expiring memberships, waitlist');
    await navClick(a, 'Dashboard', 1000);
    await drift(a, 520, 330, 600); await sleep(1000);
    await drift(a, 1250, 330, 700); await sleep(1300);
    cap(a, 'Plans', 'Unlimited, class packs and drop-in plans');
    await navClick(a, 'Plans', 1000);
    await drift(a, 700, 500, 600); await sleep(2300);
    cap(a, 'Assign a plan', 'Pick a member and a plan in one dialog');
    await navClick(a, 'Members', 500);
    const li = await a.evaluateHandle(() => [...document.querySelectorAll('li')].find((l) => /zeynep\.member/.test(l.innerText) && l.querySelector('button[data-action="membership"]')));
    const b = await li.asElement().$('button[data-action="membership"]');
    await hclick(a, b, { pause: 300 });
    await a.waitForSelector('#membership-dialog[open]'); await shiftDialog(a, '#membership-dialog'); await zoomTo(a, 1.15);
    await ffwd(a, () => a.waitForFunction(() => /Active|Expired|Frozen|No membership/.test(document.getElementById('membership-current').innerText), { timeout: 15000 }));
    await a.evaluate(() => document.getElementById('asg-plan').scrollIntoView({ block: 'center', behavior: 'smooth' }));
    await sleep(1200);
    const { x, y } = await elCenter(a, '#asg-plan'); await moveTo(a, x, y, 20); await sleep(300);
    const pid = await a.$$eval('#asg-plan option', (os) => os.find((o) => /8-Class Pack/.test(o.textContent)).value);
    await a.select('#asg-plan', pid); await sleep(1500);
    cap(a, 'Simulated payment', 'Plan and payment are recorded together; no real gateway');
    await a.select('#asg-method', 'card').catch(async () => { await a.select('#asg-method', 'Card'); });
    await sleep(1700);
    await hclick(a, '#assign-button', { pause: 300 });
    await ffwd(a, () => a.waitForFunction(() => /assigned|Plan/i.test(document.getElementById('membership-message').innerText), { timeout: 15000 }).catch(async () => { console.log('NO ASSIGN MSG', await a.evaluate(() => [document.getElementById('membership-message').innerText, document.getElementById('assign-button').disabled, document.getElementById('asg-plan').value, document.getElementById('asg-amount')?.value].join('|'))); }));
    await sleep(600);
    await a.evaluate(() => document.getElementById('membership-current').scrollIntoView({ block: 'center', behavior: 'smooth' }));
    await sleep(2600);
    log('assigned:', (await a.$eval('#membership-message', (e) => e.innerText).catch(() => '')).slice(0, 60));
    await a.keyboard.press('Escape');
    cap(a, 'QR check-in poster', 'The studio shows a QR code and a six-character code');
    await go(a, '/admin/settings.html', 500);
    await hclick(a, '#qr-section summary', { pause: 800 });
    await a.evaluate(() => { document.getElementById('poster').scrollIntoView({ block: 'center', behavior: 'smooth' }); });
    await sleep(3000);
  });
  await a.close();
}
if (want('v_checkin')) {
  const mem = await newPage();
  await login(mem, 'ayse.member');
  await go(mem, '/home.html', 500);
  await record(mem, 'v_checkin', async () => {
    cap(mem, 'Check in from the phone', 'The member opens Check-in and types the code');
    await sleep(1400);
    await hclick(mem, 'a[href*="check-in"]', { pause: 1200 });
    await sleep(2600);
  });
  await mem.close();
}
if (want('v_mobile')) {
  const mo = await newPage(390, 844, true, 1);
  await login(mo, 'ayse.member');
  await go(mo, '/home.html', 500);
  await record(mo, 'v_mobile', async () => {
    cap(mo, 'Mobile view (390 px)', 'The same app on a phone, no horizontal scrolling');
    await sleep(1400);
    await mo.evaluate(() => window.scrollTo({ top: 380, behavior: 'smooth' })); await sleep(1800);
    await mo.evaluate(() => window.scrollTo({ top: 0, behavior: 'smooth' })); await sleep(700);
    cap(mo, 'My Membership on mobile', 'Plan and remaining credits at a glance');
    await go(mo, '/my-membership.html', 1000);
    await mo.evaluate(() => window.scrollTo({ top: 300, behavior: 'smooth' })); await sleep(2600);
    const ov = await mo.evaluate(() => document.documentElement.scrollWidth > innerWidth);
    log('mobile horizontal overflow:', ov);
  });
  await mo.close();
}

// ---------- LAST: one facility setting switches the wording (studio -> campus club). Mutates settings; the seed restores it. Recorded for 1x playback with step-by-step cards. ----------
if (want('v_facility')) {
  const a = await newPage(); await login(a, 'admin.demo');
  await go(a, '/admin/dashboard.html', 700);
  await record(a, 'v_facility', async () => {
    cap(a, 'Open Settings', 'Admin menu, then Settings: Facility and class types');
    await sleep(900);
    await navClick(a, 'Settings', 300);
    await zoomTo(a, 2.0);
    await a.evaluate(() => window.scrollTo({ top: 0 })); await sleep(1600);
    cap(a, 'Any class type', 'Pilates Mat, Reformer, Yoga, HIIT and your own types');
    await a.evaluate(() => document.getElementById('class-types-list').scrollIntoView({ block: 'start', behavior: 'smooth' })); await sleep(3400);
    cap(a, 'Rename the facility', 'Delete the old name, then type Istinye Rowing Club');
    await a.evaluate(() => document.getElementById('facility-form').scrollIntoView({ block: 'center', behavior: 'smooth' })); await sleep(900);
    const nm = await elCenter(a, '#facility-name'); await moveTo(a, nm.x, nm.y, 26);
    await a.evaluate(() => document.getElementById('facility-name').classList.add('fp-hl')); await sleep(300);
    await a.evaluate((x, y) => window.__fpRipple && window.__fpRipple(x, y), nm.x, nm.y);
    await a.mouse.click(nm.x, nm.y); await sleep(500);
    await a.evaluate(() => document.getElementById('facility-name').select()); await sleep(500);
    await a.keyboard.press('Backspace'); await sleep(900);
    await a.keyboard.type('Istinye Rowing Club', { delay: 120 }); await sleep(1100);
    await a.evaluate(() => document.getElementById('facility-name').classList.remove('fp-hl'));
    cap(a, 'Pick Campus club', 'Facility type changes from Studio to Campus club');
    const st = await elCenter(a, '#facility-type'); await moveTo(a, st.x, st.y, 24); await sleep(300);
    await a.evaluate((x, y) => { window.__fpRipple && window.__fpRipple(x, y); const s = document.getElementById('facility-type'); s.classList.add('fp-hl'); s.size = 2; s.focus(); }, st.x, st.y);
    await sleep(1600);
    await a.keyboard.press('ArrowDown'); await sleep(1300);
    await a.evaluate(() => { const s = document.getElementById('facility-type'); s.removeAttribute('size'); s.classList.remove('fp-hl'); });
    await sleep(500);
    log('type now:', await a.$eval('#facility-type', (e) => e.value));
    cap(a, 'Save', 'Save facility: the app reloads with the new name');
    const btn = await a.$('#facility-form button[type=submit]');
    await sleep(300);
    await Promise.all([a.waitForNavigation({ waitUntil: 'networkidle0', timeout: 20000 }).catch(() => {}), hclick(a, btn, { pause: 100 })]);
    await ffwd(a, () => a.waitForFunction(() => { const y = document.getElementById('loading'); return !y || y.offsetParent === null || y.hidden; }, { timeout: 15000 }).catch(() => {}));
    await zoomTo(a, 2.0);
    cap(a, 'New wording everywhere', 'Class becomes Session and Instructor becomes Coach');
    await a.evaluate(() => window.scrollTo({ top: 0 })); await sleep(2200);
    await a.evaluate(() => window.scrollTo({ top: 260, behavior: 'smooth' })); await sleep(2400);
    await zoomTo(a, 1.3);
    await navClick(a, 'Session management', 400);
    await ffwd(a, () => a.waitForFunction(() => !document.body.innerText.includes('Loading...') && document.querySelector('#calendar .block, #calendar [class*=block]'), { timeout: 20000 }).catch(() => {}));
    log('terms page:', (await a.evaluate(() => document.querySelector('h1')?.innerText)));
    await zoomTo(a, 1.0);
    await a.evaluate(() => window.scrollTo({ top: 300, behavior: 'smooth' })); await sleep(1800);
  });
  await a.close();
}
await closeAll();
log('done');
