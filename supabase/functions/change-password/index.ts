// An authenticated user changes their own password.
// This includes the required first change after signing in with a temporary password.
import {
  anonClient,
  callerProfile,
  internalEmail,
  CORS_HEADERS,
  MIN_PASSWORD_LENGTH,
  errorResponse,
  readJsonBody,
  jsonResponse,
  adminClient,
} from '../_shared/helpers.ts';

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS_HEADERS });
  if (req.method !== 'POST') return errorResponse('Invalid request.', 405);

  const adminApi = adminClient();
  const profile = await callerProfile(req, adminApi);
  if (!profile) return errorResponse('Session expired. Please sign in again.', 401);

  const body = await readJsonBody(req);
  const newPassword = String(body?.new_password ?? '');
  if (newPassword.length < MIN_PASSWORD_LENGTH) {
    return errorResponse(`Password must be at least ${MIN_PASSWORD_LENGTH} characters.`);
  }
  if (newPassword.length > 72) return errorResponse('Password can be at most 72 characters.');

  // Require the current password unless this is the mandatory first change.
  // This makes it harder to take over an account with a stolen session.
  const { data: status } = await adminApi
    .from('profiles')
    .select('must_change_password')
    .eq('id', profile.id)
    .single();
  if (!status?.must_change_password) {
    const currentPassword = String(body?.current_password ?? '');
    if (!currentPassword) return errorResponse('Enter your current password.');
    const { error: signInError } = await anonClient().auth.signInWithPassword({
      email: internalEmail(profile.username),
      password: currentPassword,
    });
    if (signInError) return errorResponse('Incorrect current password.', 401);
  }

  const { error } = await adminApi.auth.admin.updateUserById(profile.id, { password: newPassword });
  if (error) return errorResponse('Password could not be changed. Please try a different password.', 400);

  await adminApi.from('profiles').update({ must_change_password: false }).eq('id', profile.id);
  return jsonResponse({ message: 'Your password has been changed.' });
});
