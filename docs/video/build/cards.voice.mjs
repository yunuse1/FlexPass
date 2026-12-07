// Renders the four non-demo scenes (title+problem, architecture, value, closing) as animated HTML pages and records them.
import fs from 'node:fs'; import path from 'node:path';
import { here, root, OUT, newPage, closeAll, sleep, record } from './lib.mjs';
const dur = JSON.parse(fs.readFileSync(path.join(OUT, 'durations.json'), 'utf8'));
const FONTS = path.join(root, 'public/fonts');
const arch = path.join(root, 'docs/diagrams/architecture.png');
fs.mkdirSync(path.join(OUT, 'cards'), { recursive: true });

const css = `
@font-face{font-family:BC;font-weight:700;src:url(file://${FONTS}/bc-700-latin.woff2) format("woff2")}
@font-face{font-family:BC;font-weight:600;src:url(file://${FONTS}/bc-600-latin.woff2) format("woff2")}
:root{--navy:#13254a;--navy2:#1d3566;--blue:#2b4a85;--sand:#efe5d1;--sand2:#f7f2e8;--bg:#f4f6fa;--text:#16203a;--gold:#e8a317;--muted:#5d6782}
*{box-sizing:border-box;margin:0}
html,body{width:1920px;height:1080px;overflow:hidden}
body{font-family:system-ui,-apple-system,"Segoe UI",Roboto,Arial,sans-serif;color:var(--sand2);background:radial-gradient(1200px 800px at 20% 10%,#1d3566 0%,#13254a 55%,#0c1a38 100%);position:relative}
body:not(.go) *{animation-play-state:paused!important}
.h{font-family:BC,"Arial Narrow",sans-serif;font-weight:700;letter-spacing:.01em}
.fade{opacity:0;transform:translateY(18px);animation:in .7s ease-out forwards}
@keyframes in{to{opacity:1;transform:none}}
@keyframes out{to{opacity:0;transform:translateY(-14px)}}
.abs{position:absolute;inset:0}
.logo{display:inline-flex;align-items:center;gap:24px}
.diamond{width:84px;height:84px;background:var(--gold);transform:rotate(45deg) scale(.7);border-radius:10px}
`;
const wrap = (body, extra = '') => `<!doctype html><html><head><meta charset="utf-8"><style>${css}${extra}</style></head><body>${mergeStyles(body)}</body></html>`;
const d = (n) => `style="animation-delay:${n}s"`;
// merge duplicate style="" attributes inside a tag (the d() helper adds one)
const mergeStyles = (html) => html.replace(/<[a-z][^<>]*>/g, (tag) => { const m = [...tag.matchAll(/ style="([^"]*)"/g)]; if (m.length < 2) return tag; const merged = m.map((x) => x[1].replace(/;?$/, ';')).join(''); let first = true; return tag.replace(/ style="[^"]*"/g, () => { if (first) { first = false; return ` style="${merged}"`; } return ''; }); });

const cards = {
  s01_title: wrap(`
    <div class="abs" style="display:flex;flex-direction:column;align-items:center;justify-content:center;animation:out .6s 4.6s ease-in forwards">
      <div class="logo fade" ${d(.2)}><div class="diamond"></div><div class="h" style="font-size:200px;line-height:1">FlexPass</div></div>
      <div class="fade" style="font-size:44px;margin-top:30px;color:var(--sand)" ${d(1)}>Membership &amp; class passes for small studios and campus clubs</div>
      <div class="fade" style="font-size:30px;margin-top:20px;color:#9fb0d6" ${d(1.6)}>Member app + instructor / admin dashboard</div>
    </div>
    <div class="abs" style="padding:150px 220px;opacity:0;animation:in .7s 5.4s ease-out forwards">
      <div class="h" style="font-size:96px;color:var(--gold)">The problem</div>
      <div style="font-size:50px;margin-top:20px;color:var(--sand)">Small studios and clubs run on tools never built for this</div>
      <div style="display:flex;gap:40px;margin-top:70px">
        ${[['WhatsApp groups', 'for booking and "is there a place?"', 6.0], ['Excel sheets', 'for plans, credits and payments', 8.0], ['No-shows', 'empty places and lost revenue', 10.4]].map(([a, b, term]) => `
        <div class="fade" ${d(term)} style="flex:1;background:rgba(255,255,255,.07);border:2px solid rgba(239,229,209,.25);border-radius:24px;padding:46px 40px;min-height:300px">
          <div class="h" style="font-size:70px;color:#fff">${a}</div><div style="font-size:36px;margin-top:20px;color:var(--sand)">${b}</div></div>`).join('')}
      </div>
    </div>`),

  s02_arch: wrap(`
    <div class="abs" style="background:var(--bg)"></div>
    <div class="h fade" style="position:absolute;left:90px;top:56px;font-size:84px;color:var(--navy)" ${d(.1)}>Architecture</div>
    <div class="fade" style="position:absolute;left:90px;top:152px;font-size:30px;color:var(--muted)" ${d(.4)}>Static PWA client &rarr; Supabase back end</div>
    <div class="fade" style="position:absolute;left:90px;top:215px;width:1000px;height:735px;background:#fff;border-radius:22px;box-shadow:0 6px 30px rgba(19,37,74,.15);display:flex;align-items:center;justify-content:center;padding:14px" ${d(.6)}>
      <img src="file://${arch}" style="max-width:100%;max-height:100%"></div>
    <div style="position:absolute;left:1160px;top:215px;width:700px;display:flex;flex-direction:column;gap:16px;color:var(--text)">
      ${[['Client', 'Static PWA: HTML, CSS, vanilla JS (no build)', 2.2], ['Auth', 'Supabase Auth sign-in, role-based access', 4.6], ['Database', 'PostgreSQL, Row Level Security on every table', 6.6], ['RPC', 'SECURITY DEFINER functions: booking, credits, check-in', 8.8], ['Realtime', 'Live updates to the member', 11.4], ['Edge Functions', 'Login and admin user management', 12.8], ['pg_cron', 'No-show job every 10 min, expiry daily', 14.4]].map(([a, b, term]) => `
      <div class="fade" ${d(term)} style="background:#fff;border-left:8px solid var(--blue);border-radius:14px;padding:18px 26px;box-shadow:0 2px 12px rgba(19,37,74,.10)">
        <div class="h" style="font-size:44px;color:var(--navy)">${a}</div><div style="font-size:26px;color:var(--muted);margin-top:2px">${b}</div></div>`).join('')}
    </div>`).replace('color:var(--sand2);', 'color:var(--text);'),

  s10_value: wrap(`
    <div class="abs" style="padding:90px 130px">
      <div class="h fade" style="font-size:96px;color:var(--gold)" ${d(.1)}>Value</div>
      <div class="fade" style="font-size:40px;color:var(--sand);margin-top:10px" ${d(.4)}>Planned SaaS subscription (report section 5.11)</div>
      <div style="display:flex;gap:36px;margin-top:60px">
        ${[['2,500 TRY', 'per month', 'Studio plan', 2.2], ['90,000 TRY', 'per year', 'Campus club licence', 4.4], ['7 to 44 %', 'cheaper', 'than entry plans of Mindbody, Glofox, Momence', 7.0]].map(([a, b, c, term]) => `
        <div class="fade" ${d(term)} style="flex:1;background:rgba(255,255,255,.08);border:2px solid rgba(239,229,209,.25);border-radius:26px;padding:44px 36px;min-height:340px">
          <div class="h" style="font-size:104px;color:#fff;line-height:1">${a}</div><div style="font-size:42px;color:var(--gold);margin-top:8px">${b}</div><div style="font-size:32px;margin-top:26px;color:var(--sand)">${c}</div></div>`).join('')}
      </div>
      <div class="fade" ${d(9.6)} style="margin-top:44px;font-size:40px;color:#fff">Estimated benefit: about <b style="color:var(--gold)">157,600 TRY per studio per year</b> (admin time, fewer no-shows, fewer errors)</div>
      <div class="fade" ${d(12.4)} style="margin-top:22px;font-size:28px;color:#9fb0d6">All figures are assumptions, not validated with customers. Currency: TRY, nominal.</div>
    </div>`),

  s11_close: wrap(`
    <div class="abs" style="display:flex;flex-direction:column;align-items:center;justify-content:center">
      <div class="logo fade" ${d(.1)}><div class="diamond"></div><div class="h" style="font-size:210px;line-height:1">FlexPass</div></div>
      <div class="fade" style="font-size:56px;margin-top:40px;color:var(--sand)" ${d(.9)}>Group 21 &nbsp;·&nbsp; SWE307 &nbsp;·&nbsp; Istinye University</div>
      <div class="fade" style="font-size:34px;margin-top:22px;color:#9fb0d6" ${d(1.6)}>Thank you</div>
    </div>`),
};

const only = process.argv.slice(2);
const MIN = { s01_title: 0, s02_arch: 0, s10_value: 0, s11_close: 0 };
const p = await newPage(1920, 1080, false, 1);
for (const [id, html] of Object.entries(cards)) {
  if (only.length && !only.includes(id)) continue;
  const f = path.join(OUT, 'cards', id + '.html'); fs.writeFileSync(f, html);
  await p.goto('file://' + f, { waitUntil: 'load' }); await sleep(500);
  await p.screenshot({ path: path.join(OUT, 'cards', id + '.png') });
  const D = Math.max(dur[id] + 0.5, id === 's10_value' ? 12.6 : 0);
  await record(p, id, async () => { await p.evaluate(() => document.body.classList.add('go')); await sleep(D * 1000); });
  console.log(id, 'recorded', D.toFixed(1));
}
await closeAll();
