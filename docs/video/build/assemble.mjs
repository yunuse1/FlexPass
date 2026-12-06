// v3 (silent): assembles docs/video/FlexPass_Demo.mp4 from out/raw/*.mp4 (+ *.caps.json / *.ff.json). No narration, no music; silent AAC track for compatibility.
// Usage: node assemble.mjs   (run cards.mjs and demo.mjs first; narrate.mjs is NOT needed)
import fs from 'node:fs'; import path from 'node:path'; import { execFileSync } from 'node:child_process';
import { root, OUT, RAW, newPage, closeAll, sleep } from './lib.mjs';
import { SECTIONS, DUR, DUR_B, TRIM, ORDER as ORDER_ALL } from './plan.mjs';
const B = process.env.VARIANT === 'B'; // B = 2-minute backup cut
const ORDER = B ? ORDER_ALL.filter((s) => s.id !== 'v_checkin') : ORDER_ALL;
import { page as wrap, capHtml, pillHtml } from './style.mjs';

const FF = '/opt/homebrew/bin/ffmpeg', FP = '/opt/homebrew/bin/ffprobe';
const ff = (args) => execFileSync(FF, ['-v', 'error', '-y', ...args], { stdio: ['ignore', 'inherit', 'inherit'] });
const probe = (f) => parseFloat(execFileSync(FP, ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', f]).toString());
const SC = path.join(OUT, B ? 'scenes_B' : 'scenes_A'); fs.mkdirSync(SC, { recursive: true });
const OV = path.join(OUT, 'ov'); fs.mkdirSync(OV, { recursive: true });
const BUDGET = Number(process.env.DEMO_BUDGET || 80); // target seconds for all browser clips together
const FAST = 8, MIN_CAP = 3.0;
const rd = (f, d) => (fs.existsSync(f) ? JSON.parse(fs.readFileSync(f, 'utf8')) : d);

// ---- overlay PNGs (transparent) ----
const pg = await newPage(1920, 1080, false, 1);
async function png(body, file, extra = '') {
  const h = path.join(OV, path.basename(file, '.png') + '.html');
  fs.writeFileSync(h, wrap(body, 'body{background:transparent!important}' + extra));
  await pg.goto('file://' + h, { waitUntil: 'load' }); await sleep(250);
  await pg.screenshot({ path: file, omitBackground: true });
}
for (const n of Object.keys(SECTIONS)) await png(pillHtml(SECTIONS[n].pill), path.join(OV, `pill${n}.png`));
await png(`<div class="abs" style="background:radial-gradient(1500px 900px at 65% 40%,#1b2f5e 0%,#13254a 60%,#0c1a38 100%)"></div>
  <div style="position:absolute;left:${1300 - 238}px;top:${(1080 - 984) / 2}px;width:476px;height:984px;border-radius:66px;background:#05070d;box-shadow:0 20px 60px rgba(0,0,0,.5);border:3px solid #3a4a72"></div>`, path.join(OV, 'phone_bg.png'), 'body{background:#13254a!important}');

// ---- fast-forward the marked waits; returns mapper raw time -> clip time ----
function fix(id) {
  const src = path.join(RAW, id + '.mp4'), dst = path.join(RAW, id + '.fast.mp4');
  const total = probe(src);
  let marks = rd(path.join(RAW, id + '.ff.json'), []);
  marks = marks.map(([a, b]) => [Math.max(0, a + 0.25), Math.min(total, b - 0.25)]).filter(([a, b]) => b - a > 0.8).sort((x, y) => x[0] - y[0]);
  const segs = []; let cur = 0;
  for (const [a, b] of marks) { if (a < cur) continue; if (a > cur) segs.push([cur, a, 1]); segs.push([a, b, FAST]); cur = b; }
  if (cur < total) segs.push([cur, total, 1]);
  const parts = segs.map(([a, b, sp], i) => `[0:v]trim=start=${a.toFixed(3)}:end=${b.toFixed(3)},setpts=(PTS-STARTPTS)/${sp},fps=30[v${i}]`);
  const fc = parts.join(';') + ';' + segs.map((_, i) => `[v${i}]`).join('') + `concat=n=${segs.length}:v=1:a=0[o]`;
  ff(['-i', src, '-filter_complex', fc, '-map', '[o]', '-an', '-c:v', 'libx264', '-crf', '17', '-preset', 'fast', '-pix_fmt', 'yuv420p', '-r', '30', dst]);
  const map = (term) => { let acc = 0; for (const [a, b, sp] of segs) { if (term >= b) acc += (b - a) / sp; else { if (term > a) acc += (term - a) / sp; break; } } return acc; };
  return { dst, map, len: segs.reduce((s, [a, b, sp]) => s + (b - a) / sp, 0) };
}
const demos = ORDER.filter((s) => s.kind !== 'card');
const fixed = {}; for (const s of demos) fixed[s.id] = fix(s.id);
const cardDur = (id) => (id.startsWith('sec') ? (B ? DUR_B.choose : SECTIONS[id.slice(3)].dur) : (B ? DUR_B[id] : DUR[id]));
const cardsTotal = ORDER.filter((s) => s.kind === 'card').reduce((a, s) => a + cardDur(s.id), 0);
const ONE = new Set(B ? [] : demos.map((s) => s.id)); // main cut: every demo clip at 1x
const rawTotal = demos.reduce((a, s) => a + fixed[s.id].len - (TRIM[s.id] || 0), 0);
const oneTotal = 0;
const S0 = B ? Math.max(1, rawTotal / (Number(process.env.TOTAL || 118) - cardsTotal)) : 1;
console.log('demo clips', rawTotal.toFixed(1), 's -> speed', S0.toFixed(2), 'facility 1x', oneTotal.toFixed(1));

const FADE = 0.25;
const report = [];
for (const s of ORDER) {
  const outf = path.join(SC, s.id + '.mp4');
  const enc = ['-c:v', 'libx264', '-crf', '19', '-preset', 'medium', '-pix_fmt', 'yuv420p', '-r', '30', '-an'];
  if (s.kind === 'card') {
    const D = cardDur(s.id); const A = s.id.startsWith('sec') ? SECTIONS[s.id.slice(3)].dur : DUR[s.id]; const sp = A / D;
    ff(['-ss', '0.15', '-i', path.join(RAW, s.id + '.mp4'), '-t', D.toFixed(3), '-vf', `setpts=PTS/${sp.toFixed(4)},fps=30,fade=t=in:st=0:d=${FADE},fade=t=out:st=${(D - FADE).toFixed(2)}:d=${FADE}`, ...enc, outf]);
    report.push({ id: s.id, dur: D }); continue;
  }
  const fx = fixed[s.id]; const S = ONE.has(s.id) ? 1 : S0; const D = (fx.len - (TRIM[s.id] || 0)) / S;
  const caps = rd(path.join(RAW, s.id + '.caps.json'), []).map((c) => ({ ...c, a: fx.map(c.term) / S }));
  caps.forEach((c, i) => { c.b = i + 1 < caps.length ? caps[i + 1].a : D; if (c.b - c.a < MIN_CAP) console.warn('WARN short caption', s.id, c.title, (c.b - c.a).toFixed(1)); });
  const inputs = ['-i', fx.dst]; let idx = 1; const fc = [];
  if (s.kind === 'mobile') {
    inputs.push('-loop', '1', '-framerate', '30', '-t', D.toFixed(2), '-i', path.join(OV, 'phone_bg.png')); idx++;
    fc.push(`[0:v]setpts=PTS/${S},fps=30,scale=-2:950:flags=lanczos,trim=duration=${D.toFixed(3)},setpts=PTS-STARTPTS[vv]`);
    fc.push(`[1:v][vv]overlay=x=1300-w/2:y=(H-h)/2:shortest=1[b0]`);
  } else fc.push(`[0:v]setpts=PTS/${S},fps=30,trim=duration=${D.toFixed(3)},setpts=PTS-STARTPTS[b0]`);
  let last = 'b0'; let k = 0;
  const addOv = (file, a, b, fade) => {
    inputs.push('-loop', '1', '-framerate', '30', '-t', D.toFixed(2), '-i', file); const i = idx++;
    fc.push(`[${i}:v]format=rgba${fade ? `,fade=t=in:st=${a.toFixed(2)}:d=0.3:alpha=1,fade=t=out:st=${(b - 0.3).toFixed(2)}:d=0.3:alpha=1` : ''}[ov${k}]`);
    fc.push(`[${last}][ov${k}]overlay=0:0:format=auto[o${k}]`); last = `o${k}`; k++;
  };
  addOv(path.join(OV, `pill${s.choose}.png`), 0, D, false);
  for (const [i, c] of caps.entries()) { const f = path.join(OV, `${s.id}_cap${i}.png`); await png(capHtml(c.title, c.desc, 'animation:none'), f); addOv(f, c.a, c.b, true); }
  fc.push(`[${last}]fade=t=in:st=0:d=${FADE},fade=t=out:st=${(D - FADE).toFixed(2)}:d=${FADE},format=yuv420p[vout]`);
  ff([...inputs, '-filter_complex', fc.join(';'), '-map', '[vout]', ...enc, '-t', D.toFixed(3), outf]);
  report.push({ id: s.id, dur: +D.toFixed(2), caps: caps.map((c) => [+c.a.toFixed(1), +(c.b - c.a).toFixed(1), c.title]) });
}
await closeAll();

// ---- concat + silent AAC ----
const list = path.join(OUT, B ? 'scenes_B.txt' : 'scenes_A.txt'); fs.writeFileSync(list, ORDER.map((s) => `file '${path.join(SC, s.id + '.mp4')}'`).join('\n'));
const joined = path.join(OUT, B ? 'joined_B.mp4' : 'joined_A.mp4');
ff(['-f', 'concat', '-safe', '0', '-i', list, '-c', 'copy', joined]);
const final = path.join(root, B ? 'docs/video/FlexPass_Demo_2min.mp4' : 'docs/video/FlexPass_Demo.mp4');
ff(['-i', joined, '-f', 'lavfi', '-i', 'anullsrc=r=44100:cl=stereo', '-shortest', '-c:v', 'copy', '-c:a', 'aac', '-b:a', '64k', '-movflags', '+faststart', final]);
console.log('FINAL', probe(final).toFixed(1), 's', (fs.statSync(final).size / 1e6).toFixed(1), 'MB');
let acc = 0; for (const r of report) { console.log(r.id.padEnd(10), 'starts', acc.toFixed(1), 'dur', r.dur, r.caps ? JSON.stringify(r.caps) : ''); acc += r.dur; }
