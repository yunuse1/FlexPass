// Login with a username and password. Failed attempt limits are enforced here.
import {
  anonClient,
  CORS_HEADERS,
  errorResponse,
  internalEmail,
  clientIp,
  readJsonBody,
  normalizeUsername,
  jsonResponse,
  adminClient,
} from '../_shared/helpers.ts';

const GENERIC_ERROR = 'Incorrect username or password.';
const IP_LIMIT = 20; // At most 20 failed attempts per IP in 15 minutes.
const MIN_DURATION_MS = 600; // Response timing must not reveal whether a username exists.

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS_HEADERS });
  if (req.method !== 'POST') return errorResponse('Invalid request.', 405);

  // Every response takes at least MIN_DURATION_MS so unknown users are not rejected faster.
  const startTime = Date.now();
  const response = await handle(req);
  const remaining = MIN_DURATION_MS - (Date.now() - startTime);
  if (remaining > 0) await new Promise((r) => setTimeout(r, remaining));
  return response;
});

async function handle(req: Request): Promise<Response> {
  const body = await readJsonBody(req);
  const username = normalizeUsername(body?.username);
  const password = String(body?.password ?? '');
  if (!username || !password || username.length > 60 || password.length > 200) {
    return errorResponse(GENERIC_ERROR, 401);
  }

  const adminApi = adminClient();
  const ip = clientIp(req);

  // 1) Check whether the username is locked.
  const { data: lockoutEndsAt } = await adminApi.rpc('lockout_ends_at', { p_username: username });
  if (lockoutEndsAt) {
    const minutes = Math.max(1, Math.ceil((new Date(lockoutEndsAt).getTime() - Date.now()) / 60000));
    return errorResponse(`Too many failed attempts. Please try again in about ${minutes} minutes.`, 429);
  }

  // 2) Apply the per-IP limit.
  if (ip) {
    const { count } = await adminApi
      .from('login_attempts')
      .select('id', { count: 'exact', head: true })
      .eq('ip', ip)
      .eq('result', 'failed')
      .gt('attempted_at', new Date(Date.now() - 15 * 60000).toISOString());
    if ((count ?? 0) >= IP_LIMIT) {
      return errorResponse('Too many failed attempts. Please try again later.', 429);
    }
  }

  const recordAttempt = (result: 'success' | 'failed') =>
    adminApi.from('login_attempts').insert({ username: username, ip, result });

  // 3) Sign in.
  const anon = anonClient();
  const { data, error } = await anon.auth.signInWithPassword({
    email: internalEmail(username),
    password: password,
  });
  if (error || !data.session || !data.user) {
    await recordAttempt('failed');
    return errorResponse(GENERIC_ERROR, 401);
  }

  // 4) Verify that an active profile exists and the username belongs to this account.
  // A member could change the internal email through the Supabase Auth API to another username;
  // accept sign-in only when the submitted username matches the profile.
  const { data: profile } = await adminApi
    .from('profiles')
    .select('active, must_change_password, username')
    .eq('id', data.user.id)
    .maybeSingle();
  if (!profile || !profile.active || profile.username !== username) {
    await anon.auth.signOut().catch(() => {});
    await recordAttempt('failed');
    return errorResponse(GENERIC_ERROR, 401);
  }

  await recordAttempt('success');
  return jsonResponse({
    session: {
      access_token: data.session.access_token,
      refresh_token: data.session.refresh_token,
    },
    must_change_password: profile.must_change_password,
  });
}
