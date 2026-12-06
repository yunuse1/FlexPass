// FlexPass extra test run (API + browser) for test cases that need real auth users:
// TC-13, 43, 44, 45, 46, 54 (UI), 57, 62 (UI), 63 (UI), 64 (UI), 65, 66, 75, 76 (calendar load + 100 concurrent RPCs).
// Uses a temporary admin, instructor and members (usernames zztc_*) created through the Auth admin API with the
// service role key from ../../../.env (never printed). The demo accounts are not used and never locked.
// Everything created is removed at the end. No file under docs/screenshots is touched.
// Usage: node run-extra.mjs
import puppeteer from 'puppeteer-core';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { execSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../../..');
const BASE = process.env.BASE || 'http://localhost:8791';
const env = Object.fromEntries(fs.readFileSync(path.join(root, '.env'), 'utf8').split('\n').filter((l) => l.includes('=')).map((l) => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1).trim()]));
const URL_ = env.SUPABASE_URL_EN;
const SERVICE = env.SUPABASE_SERVICE_ROLE_KEY_EN;
const ANON = fs.readFileSync(path.join(root, 'public/js/config.js'), 'utf8').match(/PUBLISHABLE_KEY = '([^']+)'/)[1];
const cfg = JSON.parse(fs.readFileSync(path.join(here, '../puppeteer-config.json'), 'utf8'));

const results = [];
const note = (tc, ok, detail = '') => { results.push({ tc, ok, detail }); console.log(ok ? 'PASS' : 'FAIL', tc, '|', detail); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const pw = () => crypto.randomBytes(12).toString('base64url') + 'aA1';
const istanbulToday = () => new Date(Date.now() + 3 * 3600e3).toISOString().slice(0, 10);
const addDays = (d, n) => new Date(new Date(d + 'T00:00:00Z').getTime() + n * 864e5).toISOString().slice(0, 10);
const D = istanbulToday();

// ---------- HTTP helpers ----------
async function rest(method, pathq, { body, jwt, svc, prefer } = {}) {
  const key = svc ? SERVICE : ANON;
  const res = await fetch(`${URL_}/rest/v1/${pathq}`, {
    method,
    headers: { apikey: key, Authorization: `Bearer ${svc ? SERVICE : jwt ?? ANON}`, 'Content-Type': 'application/json', ...(prefer ? { Prefer: prefer } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const txt = await res.text();
  let data; try { data = txt ? JSON.parse(txt) : null; } catch { data = txt; }
  return { status: res.status, data };
}
const rpc = (name, args, jwt) => rest('POST', `rpc/${name}`, { body: args ?? {}, jwt });
const srv = (method, pathq, body, prefer) => rest(method, pathq, { body, svc: true, prefer });
async function fn(name, body, jwt) {
  const t0 = Date.now();
  const res = await fetch(`${URL_}/functions/v1/${name}`, {
    method: 'POST', headers: { apikey: ANON, Authorization: `Bearer ${jwt ?? ANON}`, 'Content-Type': 'application/json' }, body: JSON.stringify(body),
  });
  const data = await res.json().catch(() => ({}));
  return { status: res.status, data, ms: Date.now() - t0 };
}
async function authToken(username, password, tries = 0) {
  const res = await fetch(`${URL_}/auth/v1/token?grant_type=password`, {
    method: 'POST', headers: { apikey: ANON, 'Content-Type': 'application/json' }, body: JSON.stringify({ email: `${username}@members.flexpass`, password }),
  });
  const j = await res.json();
  if (!j.access_token) {
    if (res.status === 429 && tries < 40) { await sleep(20000); return authToken(username, password, tries + 1); }
    throw new Error(`token failed for ${username}: ${res.status}`);
  }
  return j.access_token;
}
async function adminCreate(username, password) {
  const res = await fetch(`${URL_}/auth/v1/admin/users`, {
    method: 'POST', headers: { apikey: SERVICE, Authorization: `Bearer ${SERVICE}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: `${username}@members.flexpass`, password, email_confirm: true }),
  });
  const j = await res.json();
  if (!j.id) throw new Error('createUser failed ' + res.status);
  return j.id;
}
async function adminDelete(id) {
  const res = await fetch(`${URL_}/auth/v1/admin/users/${id}`, { method: 'DELETE', headers: { apikey: SERVICE, Authorization: `Bearer ${SERVICE}` } });
  return res.status;
}
async function authUserExists(id) {
  const res = await fetch(`${URL_}/auth/v1/admin/users/${id}`, { headers: { apikey: SERVICE, Authorization: `Bearer ${SERVICE}` } });
  return res.status === 200;
}

// ---------- fixtures ----------
const users = {}; // key -> {id, username, password, jwt}
async function mkUser(key, role, { changePw = false } = {}) {
  const username = `zztc_${key}`;
  const password = pw();
  const id = await adminCreate(username, password);
  const r = await srv('POST', 'profiles', {
    id, username: username, full_name: `ZZTC ${key}`, role, must_change_password: changePw,
    privacy_consent_at: new Date().toISOString(), location_consent: true,
  });
  if (r.status >= 300) throw new Error(`profile insert failed ${key}: ${JSON.stringify(r.data).slice(0, 150)}`);
  users[key] = { id, username, password };
  return users[key];
}
async function jwtOf(key) { users[key].jwt ??= await authToken(users[key].username, users[key].password); return users[key].jwt; }
async function planId(name) { return (await srv('GET', `membership_plans?name=eq.${encodeURIComponent(name)}&select=id`)).data[0].id; }
async function assign(memberKey, planName) {
  const r = await rpc('membership_assign', { p_member_id: users[memberKey].id, p_plan_id: await planId(planName), p_start_date: null, p_payment_amount: null, p_payment_method: null }, await jwtOf('adm'));
  if (r.status >= 300) throw new Error('assign failed ' + JSON.stringify(r.data));
  return r.data;
}
async function mkClass(name, session_date, capacity, instructorKey = 'coach') {
  const r = await srv('POST', 'classes', { name, instructor_id: users[instructorKey].id, class_date: session_date, start_time: '12:00', end_time: '13:00', capacity, active: true }, 'return=representation');
  if (r.status >= 300) throw new Error('class insert failed ' + JSON.stringify(r.data).slice(0, 200));
  return r.data[0].id;
}
const count = async (table, q) => {
  const res = await fetch(`${URL_}/rest/v1/${table}?${q}&select=id`, { method: 'HEAD', headers: { apikey: SERVICE, Authorization: `Bearer ${SERVICE}`, Prefer: 'count=exact' } });
  return Number((res.headers.get('content-range') ?? '*/0').split('/')[1]);
};

let browser;
async function newPage() { const ctx = await browser.createBrowserContext(); return ctx.newPage(); }
const cleanupIds = [];
async function cleanup() {
  console.log('-- cleanup');
  for (const [k, u] of Object.entries(users)) { if (u?.id && k !== 'coach') await adminDelete(u.id); }
  const delSql = `
do $c$
declare r record; v_ids uuid[]; v_class uuid[];
begin
  select array_agg(id) into v_ids from public.profiles where username like 'zztc\\_%';
  select array_agg(id) into v_class from public.classes where name like 'ZZTC%';
  if v_class is not null then
    for r in select c.conrelid::regclass as term, a.attname as col from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
             where c.contype = 'f' and c.confrelid = 'public.classes'::regclass loop
      execute format('delete from %s where %I = any($1)', r.term, r.col) using v_class;
    end loop;
    delete from public.classes where id = any(v_class);
  end if;
end $c$;`;
  fs.writeFileSync('/private/tmp/claude-501/zztc_cleanup.sql', delSql);
  try { execSync('npx supabase db query --remote --yes -f /private/tmp/claude-501/zztc_cleanup.sql', { cwd: root, stdio: 'pipe' }); } catch (e) { console.log('cleanup sql failed', String(e.stderr ?? e).slice(0, 200)); }
  if (users.coach?.id) await adminDelete(users.coach.id);
  try { await fetch(`${URL_}/storage/v1/object/profile-photos`, { method: 'DELETE', headers: { apikey: SERVICE, Authorization: `Bearer ${SERVICE}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ prefixes: Object.values(users).filter((u) => u.id).map((u) => `${u.id}/photo.jpg`) }) }); } catch { /* ignore */ }
  await srv('DELETE', 'login_attempts?username=like.zztc_*');
  const left = await count('profiles', 'username=like.zztc_*');
  const leftClasses = await count('classes', 'name=like.ZZTC*');
  console.log(`cleanup: temp profiles left=${left}, temp classes left=${leftClasses}`);
}

async function main() {
  const jpeg = await (async () => {
    browser = await puppeteer.launch({ executablePath: cfg.executablePath, args: cfg.args, headless: true });
    const p = await newPage();
    const d = await p.evaluate(() => { const c = document.createElement('canvas'); c.width = 64; c.height = 64; const x = c.getContext('2d'); x.fillStyle = '#c44'; x.fillRect(0, 0, 64, 64); return c.toDataURL('image/jpeg', 0.8); });
    await p.close();
    return Buffer.from(d.split(',')[1], 'base64');
  })();

  // ---------- users ----------
  await mkUser('adm', 'admin');
  await mkUser('coach', 'instructor');
  for (const k of ['b1', 'b2', 'rt', 'ui', 'up', 'up2', 'lock1', 'lock2', 'pwd', 'target']) await mkUser(k, 'member', { changePw: k === 'pwd' });
  await jwtOf('adm');

  // ====================== TC-43 / 44 / 46 / 45 (login lockout, forced password) ======================
  {
    const U = users.lock1;
    const bad = [];
    for (let i = 0; i < 4; i++) bad.push((await fn('login', { username: U.username, password: 'wrong-pass-' + i })).status);
    const ok = await fn('login', { username: U.username, password: U.password });
    const lockedAfter = (await srv('POST', 'rpc/lockout_ends_at', { p_username: U.username })).data;
    note('TC-44 4 failures then correct login', bad.every((s) => s === 401) && ok.status === 200 && !!ok.data?.session && lockedAfter === null,
      `failures=${bad.join(',')} correct=${ok.status} lock after success=${lockedAfter}`);
  }
  {
    const U = users.lock2;
    const bad = [];
    for (let i = 0; i < 5; i++) bad.push((await fn('login', { username: U.username, password: 'wrong-pass-' + i })).status);
    const lockedLogin = await fn('login', { username: U.username, password: U.password });
    const lockUntil = (await srv('POST', 'rpc/lockout_ends_at', { p_username: U.username })).data;
    note('TC-43 5 failures lock the account, correct password refused', bad.slice(0, 4).every((s) => s === 401) && lockedLogin.status === 429 && !!lockUntil,
      `statuses=${bad.join(',')} correct-after-5th=${lockedLogin.status} "${lockedLogin.data?.error}"`);
    // TC-46 admin unlock (administrator only)
    const asMember = await fn('admin-members', { action: 'unlock', username: U.username }, await jwtOf('up'));
    const unl = await fn('admin-members', { action: 'unlock', username: U.username }, await jwtOf('adm'));
    const again = await fn('login', { username: U.username, password: U.password });
    note('TC-46 admin unlocks, user can log in again; member cannot unlock', asMember.status === 403 && unl.status === 200 && again.status === 200 && !!again.data?.session,
      `member unlock=${asMember.status} admin unlock=${unl.status} login after=${again.status}`);
  }
  {
    const U = users.pwd;
    const g = await fn('login', { username: U.username, password: U.password });
    const tok = g.data?.session?.access_token;
    const blocked = await rpc('my_membership', {}, tok);
    const blocked2 = await rpc('request_booking', { p_class_id: '00000000-0000-0000-0000-000000000000', p_booking_type: 'single', p_session_date: D }, tok);
    const page = await newPage();
    await page.goto(BASE + '/index.html', { waitUntil: 'networkidle0' });
    await page.type('#username', U.username); await page.type('#password', U.password);
    await Promise.all([page.waitForNavigation({ waitUntil: 'networkidle0', timeout: 20000 }).catch(() => {}), page.click('#login-form button[type=submit]')]);
    await sleep(800);
    const afterLogin = new URL(page.url()).pathname;
    await page.goto(BASE + '/home.html', { waitUntil: 'networkidle0' }); await sleep(1200);
    const afterHome = new URL(page.url()).pathname;
    await page.close();
    const chg = await fn('change-password', { new_password: pw() }, tok);
    const g2 = chg.status === 200 ? null : null;
    const flag = (await srv('GET', `profiles?id=eq.${U.id}&select=must_change_password`)).data[0].must_change_password;
    note('TC-45 temporary password forces change; pages and RPCs refused until changed',
      g.data?.must_change_password === true && /Change your password/i.test(JSON.stringify(blocked.data)) && /Change your password/i.test(JSON.stringify(blocked2.data))
      && afterLogin === '/change-password.html' && afterHome === '/change-password.html' && chg.status === 200 && flag === false,
      `login flag=${g.data?.must_change_password} rpc="${blocked.data?.message ?? ''}" redirect=${afterLogin} home->${afterHome} change=${chg.status} flag after=${flag}`);
  }

  // ====================== TC-13 concurrent booking of the last place ======================
  {
    await assign('b1', '8-Class Pack'); await assign('b2', '8-Class Pack');
    const j1 = await jwtOf('b1'); const j2 = await jwtOf('b2');
    let okRounds = 0; const det = [];
    const jadm = await jwtOf('adm');
    for (let i = 0; i < 5; i++) {
      const c = await mkClass(`ZZTC race ${i}`, addDays(D, 3 + i), 1);
      const session_date = addDays(D, 3 + i);
      // (a) both members request the single place at the same moment: places are consumed on approval, so both become pending
      const [a, b] = await Promise.all([
        rpc('request_booking', { p_class_id: c, p_booking_type: 'single', p_session_date: session_date }, j1),
        rpc('request_booking', { p_class_id: c, p_booking_type: 'single', p_session_date: session_date }, j2),
      ]);
      const ids = [a.data?.id, b.data?.id];
      const pendingN = await count('bookings', `class_id=eq.${c}&status=eq.pending`);
      // (b) staff approve both at the same moment: exactly one may win
      const [x, y] = await Promise.all(ids.map((id) => rpc('decide_booking', { p_booking_id: id, p_approve: true }, jadm)));
      const approved = await count('bookings', `class_id=eq.${c}&status=eq.approved`);
      const loser = x.status >= 300 ? 0 : 1; const loserOk = [x, y].filter((r) => r.status >= 300).length === 1 && /Session full/.test(JSON.stringify([x.data, y.data]));
      // (c) the refused member's request is rejected and the member joins the waitlist of the now full class
      const loserId = ids[loser];
      await rpc('decide_booking', { p_booking_id: loserId, p_approve: false }, jadm);
      const wl = await rpc('waitlist_join', { p_class_id: c, p_session_date: session_date }, loser === 0 ? j1 : j2);
      const waiting = await count('waitlist', `class_id=eq.${c}&status=eq.waiting`);
      if (a.data?.full === false && b.data?.full === false && pendingN === 2 && approved === 1 && loserOk && wl.data?.status === 'waiting' && waiting === 1) okRounds++;
      det.push(`pending=${pendingN} approved=${approved} waiting=${waiting} join=${wl.status}:${JSON.stringify(wl.data).slice(0, 90)} approvals=${x.status}/${y.status}`);
    }
    const credits = (await srv('GET', `memberships?member_id=in.(${users.b1.id},${users.b2.id})&select=credits_left`)).data.map((x) => x.credits_left);
    note('TC-13 two members take the last place at the same moment (requests, approvals, waitlist; 5 rounds)', okRounds === 5 && credits.every((c) => c >= 0),
      `rounds ok=${okRounds}/5 [${det.join(' ')}] credits=${credits.join(',')}`);
  }

  // ====================== TC-65 profile text and photo ======================
  {
    const jw = await jwtOf('up'); const jw2 = await jwtOf('up2'); const U = users.up;
    const upd = await rest('PATCH', `profiles?id=eq.${U.id}`, { body: { about: 'Hello from the test run' }, jwt: jw, prefer: 'return=representation' });
    const up = async (jwt, folder) => (await fetch(`${URL_}/storage/v1/object/profile-photos/${folder}/photo.jpg`, { method: 'POST', headers: { apikey: ANON, Authorization: `Bearer ${jwt}`, 'Content-Type': 'image/jpeg', 'x-upsert': 'true' }, body: jpeg })).status;
    const own = await up(jw, U.id);
    const other = await up(jw2, U.id);
    const foreignRes = await fetch(`${URL_}/storage/v1/object/sign/profile-photos/${U.id}/photo.jpg`, { method: 'POST', headers: { apikey: ANON, Authorization: `Bearer ${jw2}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ expiresIn: 60 }) });
    await rest('PATCH', `profiles?id=eq.${U.id}`, { body: { photo_path: `${U.id}/photo.jpg` }, jwt: jw });
    note('TC-65 edit profile text, upload photo to own folder, other member cannot upload into it',
      upd.status === 200 && upd.data?.[0]?.about === 'Hello from the test run' && own === 200 && foreignRes.status === 200 && (other === 400 || other === 403),
      `text saved=${upd.status} own upload=${own} other member's upload=${other} other member can see photo (signed url)=${foreignRes.status}`);
  }

  // ====================== TC-57 member lifecycle through the admin function ======================
  {
    const jw = await jwtOf('adm');
    const name = 'zztc_life'; const tmp = pw();
    const cr = await fn('admin-members', { action: 'create', username: name, full_name: 'ZZTC Life', role: 'member', temporary_password: tmp }, jw);
    const id = cr.data?.id;
    const prof = id ? (await srv('GET', `profiles?id=eq.${id}&select=role,active,must_change_password`)).data[0] : null;
    const tp = await fn('admin-members', { action: 'temporary_password', id, temporary_password: pw() }, jw);
    const role = await fn('admin-members', { action: 'update', id, role: 'instructor' }, jw);
    const roleNow = (await srv('GET', `profiles?id=eq.${id}&select=role`)).data[0].role;
    const back = await fn('admin-members', { action: 'update', id, role: 'member' }, jw);
    const deact = await fn('admin-members', { action: 'update', id, active: false }, jw);
    const loginOff = await fn('login', { username: name, password: tmp });
    const react = await fn('admin-members', { action: 'update', id, active: true }, jw);
    // data owned by this member: membership, payment, booking, notification, penalty
    const pl = await planId('8-Class Pack');
    await rpc('membership_assign', { p_member_id: id, p_plan_id: pl, p_start_date: null, p_payment_amount: 500, p_payment_method: 'cash' }, jw);
    const cls = await mkClass('ZZTC life class', addDays(D, 5), 5);
    await srv('POST', 'bookings', { class_id: cls, member_id: id, booking_type: 'single', session_date: addDays(D, 5), status: 'approved' });
    await rpc('add_penalties', { p_member_ids: [id], p_penalty_type: 'equipment_damage', p_session_date: D, p_note: 'x' }, jw);
    const before = {
      bookings: await count('bookings', `member_id=eq.${id}`), notes: await count('notifications', `recipient_id=eq.${id}`),
      memberships: await count('memberships', `member_id=eq.${id}`), payments: await count('payments', `member_id=eq.${id}`), penalties: await count('penalties', `member_id=eq.${id}`),
    };
    const del = await fn('admin-members', { action: 'delete', id }, jw);
    const after = {
      profile: await count('profiles', `id=eq.${id}`), bookings: await count('bookings', `member_id=eq.${id}`), notes: await count('notifications', `recipient_id=eq.${id}`),
      memberships: await count('memberships', `member_id=eq.${id}`), payments: await count('payments', `member_id=eq.${id}`), penalties: await count('penalties', `member_id=eq.${id}`),
      attendance: await count('attendance', `member_id=eq.${id}`), waitlist: await count('waitlist', `member_id=eq.${id}`), authUser: (await authUserExists(id)) ? 1 : 0,
    };
    const allZero = Object.values(after).every((v) => v === 0);
    note('TC-57 create, temporary password, role change, deactivate, delete member with data',
      cr.status === 200 && prof?.must_change_password === true && tp.status === 200 && role.status === 200 && roleNow === 'instructor' && back.status === 200 && deact.status === 200
      && loginOff.status === 401 && react.status === 200 && del.status === 200 && allZero && before.bookings > 0 && before.notes > 0,
      `create=${cr.status} temp-pw=${tp.status} role->instructor=${roleNow} deactivated login=${loginOff.status} delete=${del.status}; rows before delete bookings=${before.bookings} notifications=${before.notes} memberships=${before.memberships} payments=${before.payments} penalties=${before.penalties}; rows after delete: ${JSON.stringify(after)}`);
  }

  // ====================== TC-66 realtime notification latency ======================
  {
    const U = users.coach;
    const page = await newPage();
    await page.goto(BASE + '/index.html', { waitUntil: 'networkidle0' });
    await page.type('#username', U.username); await page.type('#password', U.password);
    await Promise.all([page.waitForNavigation({ waitUntil: 'networkidle0', timeout: 20000 }).catch(() => {}), page.click('#login-form button[type=submit]')]);
    await sleep(2500);
    await page.goto(BASE + '/management/approvals.html', { waitUntil: 'networkidle0' });
    await sleep(2500); // let the realtime channel subscribe
    let stamp = 0;
    await page.exposeFunction('__stamp', (term) => { if (!stamp) stamp = term; });
    await page.evaluate(() => {
      const el = document.getElementById('notification-count');
      const prev = el.textContent;
      new MutationObserver(() => { if (el.textContent !== prev && !el.hidden) window.__stamp(Date.now()); }).observe(el, { childList: true, characterData: true, subtree: true, attributes: true });
    });
    await assign('rt', '8-Class Pack');
    const c = await mkClass('ZZTC realtime', addDays(D, 4), 5);
    const t0 = Date.now();
    const r = await rpc('request_booking', { p_class_id: c, p_booking_type: 'single', p_session_date: addDays(D, 4) }, await jwtOf('rt'));
    for (let i = 0; i < 100 && !stamp; i++) await sleep(100);
    const lat = stamp ? stamp - t0 : null;
    await page.close();
    note('TC-66 instructor sees the notification in under 5 s without reload', r.data?.full === false && lat !== null && lat < 5000, `booking ${r.status}, badge updated after ${lat} ms (measured from just before the booking request)`);
  }

  // ====================== UI checks with a member (TC-63, 64, 62, 75, 76b, 54) ======================
  {
    const M = users.ui;
    await assign('ui', '8-Class Pack');
    const jw = await jwtOf('adm');
    // two payments and 5 credits
    const mem = (await srv('GET', `memberships?member_id=eq.${M.id}&status=eq.active&select=id,end_date,start_date`)).data[0];
    await rpc('payment_record', { p_membership_id: mem.id, p_amount: 600, p_method: 'cash', p_note: 'first' }, jw);
    await rpc('payment_record', { p_membership_id: mem.id, p_amount: 300, p_method: 'card', p_note: 'second' }, jw);
    await srv('PATCH', `memberships?id=eq.${mem.id}`, { credits_left: 5 });
    // bookings: pending, approved, rejected, cancelled (+ waitlist)
    const mk = async (suffix, off) => ({ id: await mkClass(`ZZTC ${suffix}`, addDays(D, off), 5), term: addDays(D, off) });
    const cp = await mk('Pending', 6), ca = await mk('Approved', 7), cr = await mk('Rejected', 8), cc = await mk('Cancelled', 9), cw = await mk('Waitlisted', 11);
    await srv('POST', 'bookings', [
      { class_id: cp.id, member_id: M.id, booking_type: 'single', session_date: cp.term, status: 'pending' },
      { class_id: ca.id, member_id: M.id, booking_type: 'single', session_date: ca.term, status: 'approved' },
      { class_id: cr.id, member_id: M.id, booking_type: 'single', session_date: cr.term, status: 'rejected' },
      { class_id: cc.id, member_id: M.id, booking_type: 'single', session_date: cc.term, status: 'cancelled' },
    ]);
    await srv('POST', 'waitlist', { class_id: cw.id, session_date: cw.term, member_id: M.id, position: 1 });

    const page = await newPage();
    await page.setViewport({ width: 1280, height: 900 });
    await page.goto(BASE + '/index.html', { waitUntil: 'networkidle0' });
    await page.type('#username', M.username); await page.type('#password', M.password);
    await Promise.all([page.waitForNavigation({ waitUntil: 'networkidle0', timeout: 20000 }).catch(() => {}), page.click('#login-form button[type=submit]')]);
    await sleep(1200);
    const loaded = async (url) => { await page.goto(BASE + url, { waitUntil: 'networkidle0' }); await page.waitForFunction(() => { const y = document.getElementById('loading'); return !y || y.hidden || y.offsetParent === null; }, { timeout: 15000 }).catch(() => {}); await sleep(600); };

    // TC-63 My Membership page vs database
    await loaded('/my-membership.html');
    const mt = await page.evaluate(() => document.querySelector('main').innerText);
    const endTxt = mem.end_date;
    const hasPlan = /8-Class Pack/i.test(mt); const hasCredits = /\b5\b/.test(mt);
    const hasPay = /600/.test(mt) && /300/.test(mt);
    const endShown = (() => { const d = new Date(endTxt + 'T00:00:00Z'); const opts = [d.toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC' }), d.toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric', timeZone: 'UTC' }), d.toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' }), d.toLocaleDateString('en-US', { month: 'long', day: 'numeric', year: 'numeric', timeZone: 'UTC' }), endTxt]; return opts.some((o) => mt.includes(o)); })();
    note('TC-63 My Membership page shows plan, credits, end date and payments from the database', hasPlan && hasCredits && hasPay && endShown, `plan=${hasPlan} credits5=${hasCredits} payments(600,300)=${hasPay} end date ${endTxt} shown=${endShown} | ${mt.replace(/\n+/g, ' ').slice(0, 200)}`);

    // TC-64 My bookings page statuses
    await loaded('/my-booking-status.html');
    const tabText = async (tab) => { await page.click(`[data-tab="${tab}"]`); await sleep(400); return page.evaluate(() => document.getElementById('booking-list').innerText.replace(/\n+/g, ' | ')); };
    const pend = await tabText('pending'); const appr = await tabText('approved'); const past = await tabText('history');
    const okPend = /ZZTC Pending/.test(pend) && /Pending approval/.test(pend);
    const okAppr = /ZZTC Approved/.test(appr);
    const okRej = /ZZTC Rejected/.test(past) && /Rejected/i.test(past);
    const okCan = /ZZTC Cancelled/.test(past) && /Cancel/i.test(past);
    await loaded('/classes.html');
    note('TC-64 My bookings shows each booking with its status (pending, approved, rejected, cancelled)', okPend && okAppr && okRej && okCan,
      `pending tab ok=${okPend}; approved tab ok=${okAppr}; past tab rejected=${okRej} cancelled=${okCan} | past: ${past.slice(0, 220)}`);

    // TC-62 calendar horizon
    await loaded('/classes.html');
    let weeks = 0;
    for (let i = 0; i < 20; i++) { const isDisabled = await page.$eval('[data-term="next"]', (b) => b.disabled); if (isDisabled) break; await page.click('[data-term="next"]'); await sleep(250); weeks++; }
    const lastDisabled = await page.$eval('[data-term="next"]', (b) => b.disabled);
    const lastLabel = await page.evaluate(() => { const b = document.querySelector('[data-term="next"]'); return (b?.parentElement?.innerText ?? '').replace(/\n+/g, ' ').slice(0, 80); });
    const monday = (d) => { const x = new Date(d + 'T00:00:00Z'); return addDays(d, -((x.getUTCDay() + 6) % 7)); };
    const limit = addDays(D, 62);
    const expectedWeeks = Math.round((new Date(monday(limit)) - new Date(monday(D))) / 864e5 / 7);
    note('TC-62 calendar browses forward up to 2 months, not beyond', lastDisabled && weeks === expectedWeeks, `forward steps=${weeks} (expected ${expectedWeeks}: week of today+62=${limit}), next button disabled at the end=${lastDisabled}, last week header "${lastLabel}"`);

    // TC-76b calendar load on a throttled 4G profile
    const client = await page.createCDPSession();
    const times = [];
    for (let i = 0; i < 3; i++) {
      await client.send('Network.enable'); await client.send('Network.setCacheDisabled', { cacheDisabled: true });
      await client.send('Network.emulateNetworkConditions', { offline: false, latency: 170, downloadThroughput: (9 * 1024 * 1024) / 8, uploadThroughput: (9 * 1024 * 1024) / 8 });
      const term = Date.now();
      await page.goto(BASE + '/classes.html', { waitUntil: 'domcontentloaded' });
      await page.waitForFunction(() => document.querySelectorAll('.block').length > 0, { timeout: 30000 }).catch(() => {});
      times.push(Date.now() - term);
      await client.send('Network.emulateNetworkConditions', { offline: false, latency: 0, downloadThroughput: -1, uploadThroughput: -1 });
    }
    note('TC-76b calendar (Classes page) ready in under 3 s on a throttled 4G profile', Math.max(...times) < 3000, `3 runs: ${times.join(', ')} ms (4G profile: 9 Mbit/s down, 9 Mbit/s up, 170 ms RTT, cache off, until the first class blocks render)`);
    await page.close();

    // TC-75 mobile 390 x 844
    const mp = await newPage();
    await mp.setViewport({ width: 390, height: 844, deviceScaleFactor: 2, isMobile: true, hasTouch: true });
    await mp.goto(BASE + '/index.html', { waitUntil: 'networkidle0' });
    const audit = async (label) => mp.evaluate((lab) => {
      const bad = [];
      const els = [...document.querySelectorAll('a[href], button, input:not([type=hidden]), select, textarea, [role=tab], summary')];
      for (const e of els) {
        const cs = getComputedStyle(e); const r = e.getBoundingClientRect();
        if (cs.visibility === 'hidden' || cs.display === 'none' || r.width === 0 || r.height === 0) continue;
        if (e.closest('[hidden], dialog:not([open])')) continue;
        if (e.type === 'checkbox' || e.type === 'radio') { const l = e.closest('label'); if (l) { const lr = l.getBoundingClientRect(); if (lr.height >= 44) continue; } }
        if (e.tagName === 'A' && e.closest('p, li, small') && !e.closest('nav, .top-menu, .tabs')) continue; // inline text links
        if (r.width < 43.5 || r.height < 43.5) bad.push(`${e.tagName.toLowerCase()}${e.id ? '#' + e.id : ''}${e.className ? '.' + String(e.className).split(' ')[0] : ''} ${Math.round(r.width)}x${Math.round(r.height)} "${(e.innerText || e.getAttribute('aria-label') || '').trim().slice(0, 18)}"`);
      }
      return { lab, overflow: document.documentElement.scrollWidth > innerWidth, sw: document.documentElement.scrollWidth, bad };
    }, label);
    const mAudits = [];
    mAudits.push(await audit('login'));
    await mp.type('#username', M.username); await mp.type('#password', M.password);
    await Promise.all([mp.waitForNavigation({ waitUntil: 'networkidle0', timeout: 20000 }).catch(() => {}), mp.click('#login-form button[type=submit]')]);
    await sleep(1200);
    for (const [lab, url] of [['home', '/home.html'], ['classes', '/classes.html'], ['bookings', '/my-booking-status.html'], ['check-in', '/check-in.html'], ['membership', '/my-membership.html']]) {
      await mp.goto(BASE + url, { waitUntil: 'networkidle0' }); await sleep(1200); mAudits.push(await audit(lab));
    }
    // booking dialog on the classes page
    await mp.goto(BASE + '/classes.html', { waitUntil: 'networkidle0' }); await sleep(1500);
    const blk = await mp.$('.block'); if (blk) { await blk.click(); await sleep(800); mAudits.push(await audit('booking dialog')); }
    await mp.close();
    fs.writeFileSync(path.join(here, 'run-extra.mobile.json'), JSON.stringify(mAudits, null, 1));
    const overflowAny = mAudits.some((a) => a.overflow);
    const badAll = mAudits.flatMap((a) => a.bad.map((b) => `${a.lab}: ${b}`));
    note('TC-75 mobile 390 x 844: no horizontal scroll, touch targets >= 44 x 44', !overflowAny && badAll.length === 0,
      `pages=${mAudits.map((a) => a.lab).join(',')} overflow=${overflowAny} small targets=${badAll.length}${badAll.length ? ' -> ' + badAll.slice(0, 12).join('; ') : ''}`);

    // TC-54 facility type: admin changes it through the UI, member UI wording changes, then restored
    const ap = await newPage();
    await ap.setViewport({ width: 1280, height: 900 });
    await ap.goto(BASE + '/index.html', { waitUntil: 'networkidle0' });
    await ap.type('#username', users.adm.username); await ap.type('#password', users.adm.password);
    await Promise.all([ap.waitForNavigation({ waitUntil: 'networkidle0', timeout: 20000 }).catch(() => {}), ap.click('#login-form button[type=submit]')]);
    await sleep(1200);
    await ap.goto(BASE + '/admin/settings.html', { waitUntil: 'networkidle0' }); await sleep(1500);
    await ap.evaluate(() => document.querySelectorAll('details').forEach((d) => { d.open = true; }));
    const names = await ap.$$eval('#facility-form input, #facility-form select', (els) => els.map((e) => `${e.tagName}#${e.id}:${e.name}`));
    const orig54 = (await srv('GET', 'settings?select=facility_name,facility_type')).data[0];
    let ui54 = { ok: false, d: 'facility form fields: ' + names.join(',') };
    try {
      const sel = await ap.$('#facility-form select'); const inp = await ap.$('#facility-form input[type=text], #facility-form input:not([type])');
      await sel.select('campus_club');
      await ap.$eval('#facility-form input[type=text], #facility-form input:not([type])', (e) => { e.value = ''; e.dispatchEvent(new Event('input', { bubbles: true })); });
      await inp.type('Test Club');
      await ap.click('#facility-form button[type=submit]'); await sleep(2500);
      const dbv = (await srv('GET', 'settings?select=facility_name,facility_type')).data[0];
      const mp2 = await newPage(); await mp2.setViewport({ width: 1280, height: 900 });
      await mp2.goto(BASE + '/index.html', { waitUntil: 'networkidle0' });
      await mp2.evaluate(() => localStorage.clear());
      await mp2.goto(BASE + '/index.html', { waitUntil: 'networkidle0' });
      await mp2.type('#username', M.username); await mp2.type('#password', M.password);
      await Promise.all([mp2.waitForNavigation({ waitUntil: 'networkidle0', timeout: 20000 }).catch(() => {}), mp2.click('#login-form button[type=submit]')]);
      await sleep(1500);
      await mp2.goto(BASE + '/classes.html', { waitUntil: 'networkidle0' }); await sleep(1500);
      const body = await mp2.evaluate(() => document.body.innerText);
      const hdr = await mp2.evaluate(() => document.querySelector('header')?.innerText ?? '');
      await mp2.close();
      ui54 = { ok: dbv.facility_type === 'campus_club' && dbv.facility_name === 'Test Club' && (/Test Club/.test(body + hdr)) && (/Session|Coach|Club/.test(body)), d: `db=${JSON.stringify(dbv)} member UI shows "Test Club"=${/Test Club/.test(body + hdr)} wording Session/Coach=${/Session|Coach/.test(body)} header="${hdr.replace(/\n/g, ' ').slice(0, 60)}"` };
    } catch (e) { ui54 = { ok: false, d: 'EXCEPTION ' + e.message.split('\n')[0] }; }
    await srv('PATCH', 'settings?id=eq.true', orig54);
    const restored = (await srv('GET', 'settings?select=facility_name,facility_type')).data[0];
    await ap.close();
    note('TC-54 facility type and name change the member wording; settings restored afterwards', ui54.ok && restored.facility_type === orig54.facility_type && restored.facility_name === orig54.facility_name, ui54.d + ` | restored=${JSON.stringify(restored)}`);
  }
  // ====================== TC-76 (RPC part): 100 concurrent booking calls by 100 different members ======================
  {
    const N = 100; const pool = (n) => Array.from({ length: n }, (_, i) => i + 1);
    const batches = async (items, size, f) => { const out = []; for (let i = 0; i < items.length; i += size) out.push(...await Promise.all(items.slice(i, i + size).map(f))); return out; };
    const ids = await batches(pool(N), 10, async (i) => { const username = `zztc_p${i}`; const password = pw(); const id = await adminCreate(username, password); users[`p${i}`] = { id, username, password }; return id; });
    await srv('POST', 'profiles', pool(N).map((i) => ({ id: users[`p${i}`].id, username: users[`p${i}`].username, full_name: `ZZTC p${i}`, role: 'member', must_change_password: false, privacy_consent_at: new Date().toISOString(), location_consent: true })));
    const unl = await planId('Monthly Unlimited');
    await srv('POST', 'memberships', pool(N).map((i) => ({ member_id: users[`p${i}`].id, plan_id: unl, start_date: D, end_date: addDays(D, 29), credits_left: null, status: 'active' })));
    const classes = []; for (let j = 0; j < 10; j++) classes.push({ id: await mkClass(`ZZTC perf ${j}`, addDays(D, 10 + j), 50), session_date: addDays(D, 10 + j) });
    const jwts = await batches(pool(N), 5, async (i) => jwtOf(`p${i}`));
    // warm the connections so that TLS set-up is not counted, then fire all 100 at once
    await Promise.all(jwts.map((jw) => rpc('my_penalty_total', {}, jw)));
    const t0 = Date.now();
    const out = await Promise.all(jwts.map(async (jw, i) => { const c = classes[i % 10]; const term = Date.now(); const r = await rpc('request_booking', { p_class_id: c.id, p_booking_type: 'single', p_session_date: c.session_date }, jw); return { ms: Date.now() - term, ok: r.data?.full === false }; }));
    const wall = Date.now() - t0;
    const ms = out.map((o) => o.ms).sort((a, b) => a - b);
    const p95 = ms[Math.ceil(ms.length * 0.95) - 1];
    const okN = out.filter((o) => o.ok).length;
    const stored = await count('bookings', `class_id=in.(${classes.map((c) => c.id).join(',')})`);
    note('TC-76a 100 concurrent booking RPC calls, p95 < 1 s', out.length === 100 && okN === 100 && stored === 100 && p95 < 1000,
      `members=${N} calls=${out.length} succeeded=${okN} rows stored=${stored} p50=${ms[49]}ms p95=${p95}ms max=${ms[99]}ms wall=${wall}ms (measured at the client, includes network)`);
    // same burst from a real browser (HTTP/2, one connection): second set of classes, 100 other bookings
    const classes2 = []; for (let j = 0; j < 10; j++) classes2.push({ id: await mkClass(`ZZTC perf b${j}`, addDays(D, 20 + j), 50), session_date: addDays(D, 20 + j) });
    const bp = await newPage();
    await bp.goto(BASE + '/index.html', { waitUntil: 'networkidle0' });
    const jobs = jwts.map((jw, i) => ({ jw, id: classes2[i % 10].id, session_date: classes2[i % 10].session_date }));
    await bp.evaluate(async (url, anon, jobs) => { await Promise.all(jobs.map((j) => fetch(`${url}/rest/v1/rpc/my_penalty_total`, { method: 'POST', headers: { apikey: anon, Authorization: `Bearer ${j.jw}`, 'Content-Type': 'application/json' }, body: '{}' }).then((r) => r.text()))); }, URL_, ANON, jobs);
    const bout = await bp.evaluate(async (url, anon, jobs) => {
      const t0 = performance.now();
      const out = await Promise.all(jobs.map(async (j) => { const term = performance.now(); const r = await fetch(`${url}/rest/v1/rpc/request_booking`, { method: 'POST', headers: { apikey: anon, Authorization: `Bearer ${j.jw}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ p_class_id: j.id, p_booking_type: 'single', p_session_date: j.session_date }) }); const d = await r.json(); return { ms: performance.now() - term, ok: d?.full === false }; }));
      return { out, wall: performance.now() - t0 };
    }, URL_, ANON, jobs);
    await bp.close();
    const bms = bout.out.map((o) => Math.round(o.ms)).sort((a, b) => a - b);
    const bp95 = bms[Math.ceil(bms.length * 0.95) - 1];
    const bok = bout.out.filter((o) => o.ok).length;
    const stored2 = await count('bookings', `class_id=in.(${classes2.map((c) => c.id).join(',')})`);
    note('TC-76a2 same 100 concurrent calls from a browser (HTTP/2), p95 < 1 s', bok === 100 && stored2 === 100 && bp95 < 1000,
      `succeeded=${bok} rows stored=${stored2} p50=${bms[49]}ms p95=${bp95}ms max=${bms[99]}ms wall=${Math.round(bout.wall)}ms`);
  }

}

try { await main(); } catch (e) { console.log('SCRIPT ERROR', e.message); note('script', false, e.message); }
await cleanup().catch((e) => console.log('cleanup error', e.message));
if (browser) await browser.close();
console.log('\nSUMMARY: ' + results.filter((r) => r.ok).length + '/' + results.length + ' passed');
fs.writeFileSync(path.join(here, 'run-extra.out.json'), JSON.stringify(results, null, 2));
