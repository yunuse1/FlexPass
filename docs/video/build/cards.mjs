// v3: renders the non-demo scenes (opening, section cards, problem, architecture, value, closing) as animated HTML and records them to out/raw/<id>.mp4.
// Usage: node cards.mjs [id ...]
import fs from 'node:fs'; import path from 'node:path';
import { root, OUT, RAW, newPage, closeAll, sleep, record } from './lib.mjs';
import { SECTIONS, DUR } from './plan.mjs';
import { page as wrap, capHtml, pillHtml } from './style.mjs';
const arch = path.join(root, 'docs/diagrams/architecture.png');
fs.mkdirSync(path.join(OUT, 'cards'), { recursive: true });
const d = (n) => `animation-delay:${n}s`;
const vis = (a, len) => `animation:cc ${len}s ${a}s both`; // caption visible for len seconds starting at a

const secCard = (n) => { const s = SECTIONS[n]; return wrap(`
  <div class="abs" style="background:radial-gradient(1500px 900px at 50% 40%,#1b2f5e 0%,#13254a 60%,#0c1a38 100%)"></div>
  <div class="abs" style="display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center">
    <div class="fade" style="font-weight:700;letter-spacing:.3em;font-size:30px;color:#e8a317;${d(.1)}">${s.label}</div>
    <div class="h fade" style="font-size:${s.title.length > 20 ? 104 : 132}px;line-height:1.05;margin-top:26px;color:#fff;${d(.2)}">${s.title.replace('&', '&amp;')}</div>
    <div class="fade" style="font-size:38px;margin-top:26px;color:#d9e1f5;${d(.4)}">${s.scope}</div>
    <div class="fade" style="width:150px;height:5px;background:#e8a317;border-radius:3px;margin-top:46px;${d(.6)}"></div>
  </div>`); };

const cards = {
  open: wrap(`
    <div class="abs" style="display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center">
      <div class="logo fade" style="${d(.2)}"><div class="diamond"></div><div class="h" style="font-size:210px;line-height:1">FlexPass</div></div>
      <div class="fade" style="font-size:50px;margin-top:34px;color:#efe5d1;${d(.6)}">Membership &amp; session passes for studios and campus clubs</div>
      <div class="fade" style="width:150px;height:5px;background:#e8a317;border-radius:3px;margin-top:44px;${d(1.0)}"></div>
      <div class="fade" style="font-size:36px;margin-top:34px;color:#9fb0d6;letter-spacing:.06em;${d(1.3)}">Group 21 &nbsp;·&nbsp; SWE307</div>
    </div>`),

  problem: wrap(`
    <div class="h fade" style="position:absolute;left:150px;top:110px;font-size:120px;color:#e8a317;${d(.1)}">The problem</div>
    <div class="fade" style="position:absolute;left:150px;top:260px;font-size:46px;color:#efe5d1;${d(.4)}">Small studios and campus clubs run on tools never built for this</div>
    <div style="position:absolute;left:150px;right:150px;top:380px;display:flex;flex-direction:column;gap:26px">
      ${[['WhatsApp groups', 'for booking and "is there a place left?"', .5], ['Excel sheets', 'for plans, credits and payments', 1.3], ['No-shows', 'empty places and quietly lost revenue', 2.1]].map(([a, b, term]) => `
      <div class="fade" style="${d(term)};background:rgba(255,255,255,.07);border:2px solid rgba(239,229,209,.25);border-radius:22px;padding:26px 40px;display:flex;align-items:baseline;gap:34px">
        <div class="h" style="font-size:66px;color:#fff;min-width:470px">${a}</div><div style="font-size:38px;color:#efe5d1">${b}</div></div>`).join('')}
    </div>
    ${capHtml('The problem', 'Spreadsheets and chat groups miscount credits and leak revenue', vis(.3, DUR.problem - .6))}
    ${pillHtml(SECTIONS[1].pill, 'animation:in .5s .3s both')}`),

  arch: wrap(`
    <div class="abs" style="background:#f4f6fa"></div>
    <div class="h fade" style="position:absolute;left:60px;top:50px;font-size:96px;color:#13254a;${d(.1)}">Architecture</div>
    <div class="fade" style="position:absolute;left:62px;top:160px;font-size:32px;color:#5d6782;${d(.4)}">Static PWA client &rarr; Supabase back end</div>
    <div class="fade" style="position:absolute;left:760px;top:36px;width:1124px;height:1008px;background:#fff;border-radius:22px;box-shadow:0 6px 30px rgba(19,37,74,.15);display:flex;align-items:center;justify-content:center;padding:12px;${d(.5)}">
      <img src="file://${arch}" style="max-width:100%;max-height:100%"></div>
    ${[['Static PWA client', 'Plain HTML, CSS and JavaScript, no build step', .4, 3.0], ['Auth + row level security', 'Role-based sign-in; RLS on every table', 3.5, 3.0], ['Secure RPC functions', 'Booking, credits and check-in run on the server', 6.6, 3.0], ['Realtime, Edge, pg_cron', 'Live updates, admin tools, no-show and expiry jobs', 9.7, 3.0]].map(([term, x, a, l]) => capHtml(term, x, vis(a, l) + ';width:680px')).join('')}
    ${pillHtml(SECTIONS[2].pill, 'animation:in .5s .3s both;background:#13254a')}`),

  value: wrap(`
    <div class="abs" style="padding:100px 130px">
      <div class="h fade" style="font-size:110px;color:#e8a317;${d(.1)}">Value</div>
      <div class="fade" style="font-size:40px;color:#efe5d1;margin-top:10px;${d(.4)}">Planned SaaS subscription (report section 5.11)</div>
      <div style="display:flex;gap:36px;margin-top:56px">
        ${[['2,500 TRY', 'per month', 'Studio plan', .6], ['90,000 TRY', 'per year', 'Campus club licence', 1.3], ['7 to 44 %', 'cheaper', 'than entry plans of Mindbody, Glofox, Momence', 2.0]].map(([a, b, c, term]) => `
        <div class="fade" style="${d(term)};flex:1;background:rgba(255,255,255,.08);border:2px solid rgba(239,229,209,.25);border-radius:26px;padding:40px 34px;min-height:320px">
          <div class="h" style="font-size:100px;color:#fff;line-height:1">${a}</div><div style="font-size:42px;color:#e8a317;margin-top:8px">${b}</div><div style="font-size:32px;margin-top:24px;color:#efe5d1">${c}</div></div>`).join('')}
      </div>
      <div class="fade" style="${d(3.0)};margin-top:40px;font-size:40px;color:#fff">Estimated benefit: about <b style="color:#e8a317">157,600 TRY per studio per year</b> (admin time, fewer no-shows, fewer errors)</div>
      <div class="fade" style="${d(4.0)};margin-top:20px;font-size:28px;color:#9fb0d6">All figures are assumptions, not validated with customers. Currency: TRY, nominal.</div>
    </div>
    ${pillHtml(SECTIONS[8].pill, 'animation:in .5s .3s both')}`),

  close: wrap(`
    <div class="abs" style="display:flex;flex-direction:column;align-items:center;justify-content:center">
      <div class="logo fade" style="${d(.1)}"><div class="diamond"></div><div class="h" style="font-size:210px;line-height:1">FlexPass</div></div>
      <div class="fade" style="font-size:56px;margin-top:40px;color:#efe5d1;${d(.5)}">Group 21 &nbsp;·&nbsp; SWE307 &nbsp;·&nbsp; Istinye University</div>
      <div class="fade" style="font-size:34px;margin-top:22px;color:#9fb0d6;${d(1.0)}">Thank you</div>
    </div>`),
};
for (const n of Object.keys(SECTIONS)) cards['sec' + n] = secCard(n);

const only = process.argv.slice(2);
const p = await newPage(1920, 1080, false, 1);
for (const [id, html] of Object.entries(cards)) {
  if (only.length && !only.includes(id)) continue;
  const f = path.join(OUT, 'cards', id + '.html'); fs.writeFileSync(f, html);
  await p.goto('file://' + f, { waitUntil: 'load' }); await sleep(500);
  const D = (id.startsWith('sec') ? SECTIONS[id.slice(3)].dur : DUR[id]) + 0.4;
  await record(p, id, async () => { await p.evaluate(() => document.body.classList.add('go')); await sleep(D * 1000); });
  await p.screenshot({ path: path.join(OUT, 'cards', id + '.png') });
  console.log(id, 'recorded', D.toFixed(1));
}
await closeAll();
