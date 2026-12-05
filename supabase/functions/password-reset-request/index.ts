// An unauthenticated user requests a password reset from an administrator.
// Return the same response whether or not the username exists to avoid disclosing accounts.
import {
  CORS_HEADERS,
  errorResponse,
  readJsonBody,
  normalizeUsername,
  jsonResponse,
  adminClient,
} from '../_shared/helpers.ts';

const TOTAL_PENDING_LIMIT = 200; // Overall limit against spam.

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS_HEADERS });
  if (req.method !== 'POST') return errorResponse('Invalid request.', 405);

  const body = await readJsonBody(req);
  const username = normalizeUsername(body?.username);
  if (!username || username.length > 60) {
    return errorResponse('Please enter your username.', 400);
  }

  const message = {
    message: 'Request received. An administrator will give you a temporary password.',
  };
  const adminApi = adminClient();

  const { count: pendingCount } = await adminApi
    .from('password_reset_requests')
    .select('id', { count: 'exact', head: true })
    .eq('status', 'pending');
  if ((pendingCount ?? 0) >= TOTAL_PENDING_LIMIT) return jsonResponse(message);

  // Do not add another pending request for the same username.
  const { data: current } = await adminApi
    .from('password_reset_requests')
    .select('id')
    .eq('entered_username', username)
    .eq('status', 'pending')
    .limit(1);
  if (current && current.length > 0) return jsonResponse(message);

  const { data: profile } = await adminApi
    .from('profiles')
    .select('id, active')
    .eq('username', username)
    .maybeSingle();

  await adminApi.from('password_reset_requests').insert({
    user_id: profile?.active ? profile.id : null,
    entered_username: username,
  });

  return jsonResponse(message);
});
