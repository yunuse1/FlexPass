// Generates one AIFF per scene with macOS say (voice: Samantha) and writes durations to out/durations.json.
// OPTIONAL (v1 voiced cut only). The silent v2 video does not need this step: run `VOICE=1 node narrate.mjs` to generate narration.
if (!process.env.VOICE) { console.log('narrate: skipped (v2 is silent). Set VOICE=1 to run.'); process.exit(0); }
import fs from 'node:fs'; import path from 'node:path'; import { execFileSync } from 'node:child_process';
import { here, OUT } from './lib.mjs';
const scenes = JSON.parse(fs.readFileSync(path.join(here, 'script.json'), 'utf8'));
const dur = {};
for (const s of scenes) {
  const f = path.join(OUT, s.id + '.aiff');
  execFileSync('say', ['-v', 'Samantha', '-r', '185', '-o', f, s.text.replace(/pg-cron/g, 'P G cron').replace(/SWE307/g, 'S W E 3 0 7').replace(/RPC/g, 'R P C')]);
  dur[s.id] = parseFloat(execFileSync('ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', f]).toString());
  console.log(s.id, dur[s.id].toFixed(2));
}
fs.writeFileSync(path.join(OUT, 'durations.json'), JSON.stringify(dur, null, 1));
console.log('total', Object.values(dur).reduce((a, b) => a + b, 0).toFixed(1));
