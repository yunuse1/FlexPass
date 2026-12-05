#!/usr/bin/env python3
"""Demo auth users via the Auth Admin API (service_role key from ./.env, never printed).
Writes generated passwords ONLY to docs/build/demo-accounts.local.md (gitignored).
Run from the repo root, then run supabase/setup/demo_seed.sql. Re-running resets passwords."""
import json, os, secrets, string, urllib.request, urllib.error
env = dict(l.strip().split('=', 1) for l in open('.env') if '=' in l)
URL, KEY = env['SUPABASE_URL_EN'], env['SUPABASE_SERVICE_ROLE_KEY_EN']
assert env['SUPABASE_PROJECT_REF_EN'] in URL, 'refusing: URL is not the EN project'
USERS = [('admin.demo', 'Admin', 'admin'), ('coach.demo', 'Coach', 'instructor'), ('ayse.member', 'Ayse Demir', 'member'),
         ('mert.member', 'Mert Kaya', 'member'), ('zeynep.member', 'Zeynep Arslan', 'member'), ('can.member', 'Can Yildiz', 'member'),
         ('elif.member', 'Elif Sahin', 'member'), ('deniz.member', 'Deniz Aydin', 'member')]
def api(method, path, body=None):
    req = urllib.request.Request(URL + path, method=method, data=json.dumps(body).encode() if body is not None else None,
        headers={'apikey': KEY, 'Authorization': 'Bearer ' + KEY, 'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req) as r: return r.status, json.loads(r.read() or b'{}')
    except urllib.error.HTTPError as e: return e.code, json.loads(e.read() or b'{}')
def find(email):
    page = 1
    while True:
        s, d = api('GET', f'/auth/v1/admin/users?page={page}&per_page=200')
        us = d.get('users', [])
        for u in us:
            if u['email'] == email: return u['id']
        if len(us) < 200: return None
        page += 1
alphabet = string.ascii_letters + string.digits
# Keep existing passwords from docs/build/demo-accounts.local.md when present (never printed).
KEEP = {}
if os.path.exists('docs/build/demo-accounts.local.md'):
    for l in open('docs/build/demo-accounts.local.md'):
        c = [x.strip() for x in l.strip().strip('|').split('|')]
        if len(c) == 3 and c[0].endswith(('.demo', '.member')): KEEP[c[0]] = c[2]
lines = ['# FlexPass demo accounts (LOCAL ONLY - do not commit)', '', '| Username | Role | Password |', '|---|---|---|']
for uname, _, role in USERS:
    pw = KEEP.get(uname) or ''.join(secrets.choice(alphabet) for _ in range(16))
    email = f'{uname}@members.flexpass'
    uid = find(email)
    if uid: s, d = api('PUT', f'/auth/v1/admin/users/{uid}', {'password': pw, 'email_confirm': True})
    else: s, d = api('POST', '/auth/v1/admin/users', {'email': email, 'password': pw, 'email_confirm': True})
    assert s in (200, 201), (uname, s, d.get('msg') or d.get('message'))
    lines.append(f'| {uname} | {role} | {pw} |')
if not KEEP:
    os.makedirs('docs/build', exist_ok=True)
    open('docs/build/demo-accounts.local.md', 'w').write('\n'.join(lines) + '\n')
    os.chmod('docs/build/demo-accounts.local.md', 0o600)
print('created/updated', len(USERS), 'auth users')
