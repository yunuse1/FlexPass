// Shared helpers for the FlexPass demo video build. puppeteer-core is resolved from docs/build/e2e (run `npm install` there first). Credentials are read from the local (gitignored) accounts file; never printed.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const puppeteer = createRequire(new URL('../../build/e2e/package.json', import.meta.url))('puppeteer-core');
export const here = path.dirname(fileURLToPath(import.meta.url));
export const root = path.resolve(here, '../../..');
export const OUT = path.join(here, 'out');
export const RAW = path.join(OUT, 'raw'); // v2 silent recordings (1920x1080)
fs.mkdirSync(RAW, { recursive: true });
export const BASE = process.env.BASE || 'http://localhost:8000';
export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const cfg = JSON.parse(fs.readFileSync(path.join(root, 'docs/build/puppeteer-config.json'), 'utf8'));
export const accounts = Object.fromEntries(
  fs.readFileSync(path.join(root, 'docs/build/demo-accounts.local.md'), 'utf8')
    .split('\n').filter((l) => l.startsWith('| ') && !l.includes('---') && !l.includes('Username'))
    .map((l) => l.split('|').map((s) => s.trim())).map((c) => [c[1], c[3]]));

export const launch = () => puppeteer.launch({ executablePath: cfg.executablePath, args: [...cfg.args, '--hide-scrollbars'], headless: true });

const OVERLAY = `
(() => {
  if (window.__fpOverlay) return; window.__fpOverlay = true;
  const add = () => {
    if (!document.body) return setTimeout(add, 20);
    const st = document.createElement('style');
    st.textContent = '#fp-cur{position:fixed;z-index:2147483647;width:26px;height:26px;pointer-events:none;left:0;top:0;transition:transform .02s;filter:drop-shadow(0 2px 3px rgba(0,0,0,.4))}'
      + '.fp-rip{position:fixed;z-index:2147483646;width:14px;height:14px;margin:-7px 0 0 -7px;border-radius:50%;border:3px solid #e8a317;pointer-events:none;animation:fprip .6s ease-out forwards}'
      + '@keyframes fprip{to{transform:scale(4);opacity:0}}'
      + '.fp-hl{outline:3px solid #e8a317 !important;outline-offset:3px;transition:outline .1s}';
    document.head.appendChild(st);
    const c = document.createElement('div'); c.id = 'fp-cur';
    c.innerHTML = '<svg viewBox="0 0 24 24" width="26" height="26"><path d="M3 2l7 18 2.6-7.4L20 10z" fill="#fff" stroke="#13254a" stroke-width="1.6" stroke-linejoin="round"/></svg>';
    document.body.appendChild(c);
        window.__fpMove = (x, y) => { c.style.transform = 'translate(' + (x / (window.__fpZ || 1)) + 'px,' + (y / (window.__fpZ || 1)) + 'px)'; };
    window.__fpRipple = (x, y) => { const r = document.createElement('div'); r.className = 'fp-rip'; r.style.left = (x / (window.__fpZ || 1)) + 'px'; r.style.top = (y / (window.__fpZ || 1)) + 'px'; document.body.appendChild(r); setTimeout(() => r.remove(), 700); };
    window.__fpMove(-50, -50);
  };
  add();
})();`;

export async function newPage(width = 1920, height = 1080, mobile = false, zoom = 1.3) {
  const browser = await launchOnce();
  const ctx = await browser.createBrowserContext();
  const page = await ctx.newPage();
  await page.setViewport({ width, height, deviceScaleFactor: 1, isMobile: mobile, hasTouch: mobile });
  await page.evaluateOnNewDocument((z) => { window.__fpZ = z; if (z !== 1) document.addEventListener('DOMContentLoaded', () => { document.documentElement.style.zoom = z; }); }, zoom);
  await page.evaluateOnNewDocument(OVERLAY);
  page.on('dialog', async (d) => { await d.accept(); });
  page.__pos = { x: width / 2, y: height / 2 };
  return page;
}
let _b; export async function launchOnce() { return (_b ||= await launch()); }
export async function closeAll() { if (_b) await _b.close(); _b = null; }

export async function ffwd(page, fn) {
  const r = page.__rec; const a = r ? (Date.now() - r.t0) / 1000 : 0;
  try { return await fn(); } finally { if (r) r.ff.push([a, (Date.now() - r.t0) / 1000]); }
}
export async function go(page, url, settle = 900) {
  await ffwd(page, async () => {
  await page.goto(BASE + url, { waitUntil: 'networkidle0' });
  await page.waitForFunction(() => { const y = document.getElementById('loading'); return !y || y.offsetParent === null || y.hidden; }, { timeout: 15000 }).catch(() => {});
  });
  await sleep(settle);
}

// Smooth cursor movement, then highlight and click.
export async function moveTo(page, x, y, steps = 28) {
  const { x: x0, y: y0 } = page.__pos;
  for (let i = 1; i <= steps; i++) {
    const term = i / steps, e = term < .5 ? 2 * term * term : 1 - Math.pow(-2 * term + 2, 2) / 2;
    const cx = x0 + (x - x0) * e, cy = y0 + (y - y0) * e;
    await page.evaluate((a, b) => window.__fpMove && window.__fpMove(a, b), cx, cy);
    await page.mouse.move(cx, cy);
    await sleep(14);
  }
  page.__pos = { x, y };
}
export async function elCenter(page, sel) {
  const h = typeof sel === 'string' ? await page.waitForSelector(sel, { visible: true, timeout: 15000 }) : sel;
  await h.evaluate((e) => e.scrollIntoView({ block: 'center', behavior: 'instant' }));
  await sleep(150);
  const b = await h.boundingBox();
  return { h, x: b.x + Math.min(b.width / 2, 60 + b.width * 0.2), y: b.y + b.height / 2 };
}
export async function hclick(page, sel, { pause = 500 } = {}) {
  const { h, x, y } = await elCenter(page, sel);
  await moveTo(page, x, y);
  await h.evaluate((e) => e.classList.add('fp-hl'));
  await sleep(350);
  await page.evaluate((a, b) => window.__fpRipple && window.__fpRipple(a, b), x, y);
  await page.mouse.click(x, y);
  await h.evaluate((e) => e.classList.remove('fp-hl')).catch(() => {});
  await sleep(pause);
}
export async function htype(page, sel, text, delay = 85) {
  const { h, x, y } = await elCenter(page, sel);
  await moveTo(page, x, y, 20);
  await page.mouse.click(x, y);
  await sleep(200);
  await h.type(text, { delay });
  await sleep(300);
}
export async function login(page, user, { show = true } = {}) {
  await go(page, '/index.html', 500);
  await htype(page, '#username', user, 45);
  // password typed instantly (masked field); value comes from the local file
  const { h, x, y } = await elCenter(page, '#password');
  await moveTo(page, x, y, 18); await page.mouse.click(x, y);
  await h.type(accounts[user], { delay: 45 });
  await sleep(300);
  await hclick(page, '#login-form button[type=submit]', { pause: 100 });
  await ffwd(page, async () => {
    await page.waitForFunction(() => /home|dashboard|approvals/.test(location.pathname), { timeout: 25000 }).catch(() => {});
    await page.waitForNetworkIdle({ idleTime: 500, timeout: 20000 }).catch(() => {});
    await page.waitForFunction(() => { const y = document.getElementById('loading'); return !y || y.offsetParent === null || y.hidden; }, { timeout: 15000 }).catch(() => {});
  });
  await sleep(900);
}

// Record a page with ffmpeg, fed by page.screencast (CDP), to out/<name>.mp4 at 30 fps.
export function cap(page, title, desc) { const r = page.__rec; if (r) r.caps.push({ term: (Date.now() - r.t0) / 1000, title, desc }); }
export async function record(page, name, fn, { crop } = {}) {
  const file = path.join(RAW, name + '.mp4');
  const rec = await page.screencast({ path: file, format: 'mp4', fps: 30, ffmpegPath: '/opt/homebrew/bin/ffmpeg', speed: 1 });
  page.__rec = { t0: Date.now(), ff: [], caps: [] };
  try { await fn(); } finally { await rec.stop(); fs.writeFileSync(path.join(RAW, name + '.ff.json'), JSON.stringify(page.__rec.ff)); fs.writeFileSync(path.join(RAW, name + '.caps.json'), JSON.stringify(page.__rec.caps)); page.__rec = null; }
  return file;
}
