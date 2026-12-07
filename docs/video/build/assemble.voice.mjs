// Assembles docs/video/FlexPass_Demo.mp4 from the recorded clips (out/*.mp4), narration (out/*.aiff) and burned-in subtitles.
// Usage: node assemble.mjs   (needs out/durations.json from narrate.mjs, clips from cards.mjs and demo.mjs)
import fs from 'node:fs'; import path from 'node:path'; import { execFileSync } from 'node:child_process';
import { here, root, OUT, newPage, closeAll, sleep } from './lib.mjs';

const FF = '/opt/homebrew/bin/ffmpeg', FP = '/opt/homebrew/bin/ffprobe';
const script = JSON.parse(fs.readFileSync(path.join(here, 'script.json'), 'utf8'));
const dur = JSON.parse(fs.readFileSync(path.join(OUT, 'durations.json'), 'utf8'));
const ff = (args) => execFileSync(FF, ['-v', 'error', '-y', ...args], { stdio: ['ignore', 'inherit', 'inherit'] });
const probe = (f) => parseFloat(execFileSync(FP, ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', f]).toString());
const SUB = path.join(OUT, 'sub'); fs.mkdirSync(SUB, { recursive: true });
const SC = path.join(OUT, 'scenes'); fs.mkdirSync(SC, { recursive: true });

// scene -> kind, clips, dashboard text
const META = {
  s01_title: { kind: 'card', clips: ['s01_title'] },
  s02_arch: { kind: 'card', clips: ['s02_arch'] },
  s03_member: { kind: 'demo', clips: ['s03_member'], n: '1', title: 'Member books a class', pts: ['Sign in (password stays masked)', 'Weekly calendar with live capacity', 'One-time booking request'] },
  s04_membership: { kind: 'demo', clips: ['s04_membership'], n: '2', title: 'My Membership', pts: ['Plan and validity dates', 'Remaining credits', 'Payment history'] },
  s05_approve: { kind: 'demo', clips: ['s05_approve'], n: '3', title: 'Instructor approves', pts: ['Requests wait in Approvals', 'One click: Approve'] },
  s06_dashboard: { kind: 'demo', clips: ['s06_dashboard'], n: '4', title: 'Admin dashboard and plans', pts: ['Active members, revenue, expiring, waitlist', 'Plans: unlimited, class pack, drop-in'] },
  s07_assign: { kind: 'demo', clips: ['s07_assign'], n: '5', title: 'Assign a plan + payment', pts: ['Renewal in a single step', 'Payment is simulated (no gateway)'] },
  s08_checkin: { kind: 'demo', clips: ['s08a_poster', 's08b_checkin'], n: '6', title: 'Check-in with QR / code', pts: ['Studio poster: QR + 6-character code', 'Member enters the code in the app'] },
  s09_mobile: { kind: 'mobile', clips: ['s09_mobile'], n: '7', title: 'Mobile view (390 px)', pts: ['Same app on a phone', 'No horizontal scrolling'] },
  s10_value: { kind: 'card', clips: ['s10_value'] },
  s11_close: { kind: 'card', clips: ['s11_close'] },
};
const PH = { x: 1230, w: 660 }; // right dashboard for demo scenes

// ---------- subtitle + dashboard images ----------
function chunks(text) {
  const out = [];
  for (const sent of text.split(/(?<=[.])\s+/)) {
    let s = sent.trim(); if (!s) continue;
    while (s.length > 78) {
      let i = s.lastIndexOf(',', 78); if (i < 30) i = s.lastIndexOf(' ', 70);
      out.push(s.slice(0, i + (s[i] === ',' ? 1 : 0)).trim()); s = s.slice(i + 1).trim();
    }
    out.push(s);
  }
  return out;
}
const esc = (term) => term.replace(/&/g, '&amp;').replace(/</g, '&lt;');
const page = await newPage(1920, 1080, false, 1);
async function png(html, file) {
  await page.setContent(`<!doctype html><html><head><meta charset="utf-8"><style>*{margin:0;box-sizing:border-box}html,body{width:1920px;height:1080px;background:transparent;overflow:hidden;font-family:system-ui,-apple-system,"Segoe UI",Arial,sans-serif}</style></head><body>${html}</body></html>`);
  await page.screenshot({ path: file, omitBackground: true });
}
const subHtml = (term, kind) => kind === 'demo' || kind === 'mobile'
  ? `<div style="position:absolute;left:${PH.x}px;width:${PH.w}px;bottom:46px;background:rgba(8,16,38,.86);color:#fff;border-radius:16px;padding:20px 26px;font-size:32px;line-height:1.35;text-align:left">${esc(term)}</div>`
  : `<div style="position:absolute;left:0;right:0;bottom:44px;display:flex;justify-content:center"><div style="max-width:1560px;background:rgba(8,16,38,.82);color:#fff;border-radius:16px;padding:16px 34px;font-size:40px;line-height:1.3;text-align:center">${esc(term)}</div></div>`;
const panelHtml = (m, kind) => `
  <div style="position:absolute;inset:0;background:radial-gradient(900px 700px at 25% 20%,#1d3566 0%,#13254a 60%,#0c1a38 100%)"></div>
  ${kind === 'mobile' ? `<div style="position:absolute;left:${(1200 - 470) / 2}px;top:${(1080 - 984) / 2}px;width:470px;height:984px;border-radius:64px;background:#05070d;box-shadow:0 20px 60px rgba(0,0,0,.5);border:3px solid #3a4a72"></div>` : ''}
  <div style="position:absolute;left:${PH.x}px;width:${PH.w}px;top:70px;color:#efe5d1">
    <div style="display:inline-block;background:#e8a317;color:#13254a;font-weight:700;letter-spacing:.12em;font-size:24px;padding:8px 18px;border-radius:999px">LIVE DEMO</div>
    <div style="font-family:'Barlow Condensed','Arial Narrow',sans-serif;font-weight:700;font-size:110px;color:#e8a317;margin-top:34px;line-height:1">${m.n}</div>
    <div style="font-family:'Barlow Condensed','Arial Narrow',sans-serif;font-weight:700;font-size:68px;color:#fff;margin-top:6px;line-height:1.05">${esc(m.title)}</div>
    <ul style="margin-top:34px;padding-left:34px;font-size:32px;line-height:1.5;color:#dfe6f7">${m.pts.map((p) => `<li style="margin-bottom:10px">${esc(p)}</li>`).join('')}</ul>
  </div>`;

const plan = {};
for (const s of script) {
  const m = META[s.id]; const A = dur[s.id];
  const cs = chunks(s.text); const tot = cs.reduce((a, c) => a + c.length, 0);
  let term = 0.35; const items = [];
  cs.forEach((c, i) => { const d = (c.length / tot) * A; const f = path.join(SUB, `${s.id}_${i}.png`); items.push({ f, a: term, b: term + d, c }); term += d; });
  for (const it of items) await png(subHtml(it.c, m.kind), it.f);
  if (m.kind !== 'card') await png(panelHtml(m, m.kind), path.join(SUB, `${s.id}_panel.png`));
  plan[s.id] = items;
}
await closeAll();

// ---------- speed-fix clips (fast-forward marked waits) ----------
const FAST = 8;
function fixClip(name) {
  const src = path.join(OUT, name + '.mp4'); const dst = path.join(OUT, name + '.fast.mp4');
  const total = probe(src);
  let marks = []; const mf = path.join(OUT, name + '.ff.json');
  if (fs.existsSync(mf)) marks = JSON.parse(fs.readFileSync(mf, 'utf8'));
  // clamp, drop short ones, keep a 0.25 s lead-in/out at normal speed for continuity
  marks = marks.map(([a, b]) => [Math.max(0, a + 0.25), Math.min(total, b - 0.25)]).filter(([a, b]) => b - a > 0.8).sort((x, y) => x[0] - y[0]);
  const segs = []; let cur = 0;
  for (const [a, b] of marks) { if (a < cur) continue; if (a > cur) segs.push([cur, a, 1]); segs.push([a, b, FAST]); cur = b; }
  if (cur < total) segs.push([cur, total, 1]);
  const parts = segs.map(([a, b, sp], i) => `[0:v]trim=start=${a.toFixed(3)}:end=${b.toFixed(3)},setpts=(PTS-STARTPTS)/${sp},fps=30[v${i}]`);
  const fc = parts.join(';') + ';' + segs.map((_, i) => `[v${i}]`).join('') + `concat=n=${segs.length}:v=1:a=0[o]`;
  ff(['-i', src, '-filter_complex', fc, '-map', '[o]', '-an', '-c:v', 'libx264', '-crf', '17', '-preset', 'fast', '-pix_fmt', 'yuv420p', '-r', '30', dst]);
  return dst;
}

// ---------- build scenes ----------
const MAXSPEED = 1.5;
const report = [];
for (const s of script) {
  const m = META[s.id]; const A = dur[s.id];
  // concatenate clips of the scene
  const fixed = m.clips.map(fixClip);
  let clip = fixed[0];
  if (fixed.length > 1) {
    const list = path.join(OUT, s.id + '.list.txt'); fs.writeFileSync(list, fixed.map((f) => `file '${f}'`).join('\n'));
    clip = path.join(OUT, s.id + '.joined.mp4'); ff(['-f', 'concat', '-safe', '0', '-i', list, '-c', 'copy', clip]);
  }
  let V = probe(clip);
  const target = A + (m.kind === 'card' ? 0.5 : 0.8);
  let speed = 1;
  if (m.kind !== 'card' && V > target) speed = Math.min(MAXSPEED, V / target);
  const Vs = V / speed;
  const D = Math.max(Vs, target);
  const items = plan[s.id];
  const inputs = []; let fc = [];
  let idx = 0;
  const addIn = (...a) => { inputs.push(...a); return idx++; };
  let base;
  const vIn = addIn('-i', clip);
  if (m.kind === 'card') {
    fc.push(`[${vIn}:v]setpts=PTS/${speed},fps=30,tpad=stop_mode=clone:stop_duration=${(D - Vs + 0.5).toFixed(2)},trim=duration=${D.toFixed(3)},setpts=PTS-STARTPTS[base]`);
  } else {
    const bg = addIn('-loop', '1', '-framerate', '30', '-term', D.toFixed(2), '-i', path.join(SUB, `${s.id}_panel.png`));
    if (m.kind === 'mobile') fc.push(`[${vIn}:v]setpts=PTS/${speed},fps=30,scale=-2:960:flags=lanczos,tpad=stop_mode=clone:stop_duration=${(D - Vs + 0.5).toFixed(2)},trim=duration=${D.toFixed(3)},setpts=PTS-STARTPTS[vv]`);
    else fc.push(`[${vIn}:v]setpts=PTS/${speed},fps=30,scale=1200:1080,tpad=stop_mode=clone:stop_duration=${(D - Vs + 0.5).toFixed(2)},trim=duration=${D.toFixed(3)},setpts=PTS-STARTPTS[vv]`);
    const pos = m.kind === 'mobile' ? `x=(1200-w)/2:y=60` : 'x=0:y=0';
    fc.push(`[${bg}:v][vv]overlay=${pos}:shortest=1[base]`);
  }
  let last = 'base';
  for (const [i, it] of items.entries()) {
    const k = addIn('-loop', '1', '-framerate', '30', '-term', D.toFixed(2), '-i', it.f);
    fc.push(`[${last}][${k}:v]overlay=0:0:enable='gte(term,${it.a.toFixed(2)})*lt(term,${it.b.toFixed(2)})'[o${i}]`);
    last = `o${i}`;
  }
  fc.push(`[${last}]fade=term=in:st=0:d=0.3,fade=term=out:st=${(D - 0.3).toFixed(2)}:d=0.3,format=yuv420p[vout]`);
  const au = addIn('-i', path.join(OUT, s.id + '.aiff'));
  fc.push(`[${au}:a]aresample=44100,aformat=channel_layouts=stereo,adelay=350|350,apad,atrim=duration=${D.toFixed(3)},afade=term=in:d=0.05,afade=term=out:st=${(D - 0.3).toFixed(2)}:d=0.3[aout]`);
  const outf = path.join(SC, s.id + '.mp4');
  ff([...inputs, '-filter_complex', fc.join(';'), '-map', '[vout]', '-map', '[aout]', '-c:v', 'libx264', '-crf', '20', '-preset', 'medium', '-r', '30', '-c:a', 'aac', '-b:a', '160k', '-ar', '44100', '-term', D.toFixed(3), outf]);
  report.push({ id: s.id, clip: +V.toFixed(1), speed: +speed.toFixed(2), narr: +A.toFixed(1), scene: +probe(outf).toFixed(1) });
  console.log(JSON.stringify(report[report.length - 1]));
}

// ---------- concat ----------
const list = path.join(OUT, 'scenes.txt'); fs.writeFileSync(list, script.map((s) => `file '${path.join(SC, s.id + '.mp4')}'`).join('\n'));
const final = path.join(root, 'docs/video/FlexPass_Demo.mp4');
ff(['-f', 'concat', '-safe', '0', '-i', list, '-c', 'copy', '-movflags', '+faststart', final]);
console.log('FINAL', probe(final).toFixed(1), 's', (fs.statSync(final).size / 1e6).toFixed(1), 'MB');
let acc = 0; for (const r of report) { console.log(r.id, 'starts', acc.toFixed(1)); acc += r.scene; }
