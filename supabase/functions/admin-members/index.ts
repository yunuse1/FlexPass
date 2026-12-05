// Member management for administrators only.
// Verify on the server that the caller is an active administrator on every request.
//
// Actions (the request body action field):
//   create             → create a member or administrator account
//   update             → update profile, username, role, active status, and admin note
//   temporary_password → set a temporary password (member changes it at first sign-in)
//   unlock             → clear a failed-sign-in lock
//   reject_request     → reject a password reset request
//   delete             → permanently remove the member and related bookings, attendance, penalties, notifications, and photos
import {
  verifyAdmin,
  CORS_HEADERS,
  MIN_PASSWORD_LENGTH,
  errorResponse,
  internalEmail,
  readJsonBody,
  USERNAME_PATTERN,
  normalizeUsername,
  jsonResponse,
  adminClient,
} from '../_shared/helpers.ts';

type Body = Record<string, unknown>;

const cleanText = (v: unknown, maxLength: number): string | null => {
  const s = String(v ?? '').trim();
  return s === '' ? null : s.slice(0, maxLength);
};
const isUuid = (v: unknown): v is string =>
  typeof v === 'string' && /^[0-9a-f-]{36}$/i.test(v);

// Unknown roles always fall back to the least privileged role (member).
const sanitizeRole = (v: unknown): 'member' | 'instructor' | 'admin' =>
  v === 'admin' ? 'admin' : v === 'instructor' ? 'instructor' : 'member';

function validatePassword(password: unknown): string | null {
  const s = String(password ?? '');
  if (s.length < MIN_PASSWORD_LENGTH) return `Password must be at least ${MIN_PASSWORD_LENGTH} characters.`;
  if (s.length > 72) return 'Password can be at most 72 characters.';
  return null;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS_HEADERS });
  if (req.method !== 'POST') return errorResponse('Invalid request.', 405);

  const adminApi = adminClient();
  const admin = await verifyAdmin(req, adminApi);
  if (!admin) return errorResponse('Administrator access is required.', 403);

  const g = await readJsonBody(req);
  if (!g) return errorResponse('Invalid request.');

  try {
    switch (g.action) {
      case 'create':
        return await createMember(adminApi, g);
      case 'update':
        return await updateMember(adminApi, g);
      case 'temporary_password':
        return await setTemporaryPassword(adminApi, g, admin.id);
      case 'unlock':
        return await unlockAccount(adminApi, g);
      case 'delete':
        return await deleteMember(adminApi, g, admin.id);
      case 'reject_request':
        return await rejectRequest(adminApi, g, admin.id);
      default:
        return errorResponse('Unknown action.');
    }
  } catch (e) {
    console.error(e);
    return errorResponse('An unexpected error occurred.', 500);
  }
});

type AdminClient = ReturnType<typeof adminClient>;

async function createMember(adminApi: AdminClient, g: Body) {
  const username = normalizeUsername(g.username);
  if (!USERNAME_PATTERN.test(username)) {
    return errorResponse('Username must have 3–30 characters using lowercase letters, digits, dots or underscores.');
  }
  const fullName = cleanText(g.full_name, 100);
  if (!fullName) return errorResponse('Full name is required.');
  const role = sanitizeRole(g.role);
  const passwordError = validatePassword(g.temporary_password);
  if (passwordError) return errorResponse(passwordError);

  const { data: existingUser } = await adminApi.from('profiles').select('id').eq('username', username).maybeSingle();
  if (existingUser) return errorResponse('This username is already in use.', 409);

  const { data: createdUser, error } = await adminApi.auth.admin.createUser({
    email: internalEmail(username),
    password: String(g.temporary_password),
    email_confirm: true,
  });
  if (error || !createdUser.user) return errorResponse('Account could not be created. The username may already be in use.', 409);

  const { error: profileError } = await adminApi.from('profiles').insert({
    id: createdUser.user.id,
    username: username,
    full_name: fullName,
    phone: cleanText(g.phone, 30),
    emergency_contact_name: cleanText(g.emergency_contact_name, 100),
    emergency_contact_phone: cleanText(g.emergency_contact_phone, 30),
    role,
    must_change_password: true,
  });
  if (profileError) {
    await adminApi.auth.admin.deleteUser(createdUser.user.id); // Roll back the partially created account.
    return errorResponse('Profile could not be created.', 500);
  }

  const note = cleanText(g.note, 2000);
  if (note) await adminApi.from('admin_notes').insert({ user_id: createdUser.user.id, note: note });

  return jsonResponse({ message: 'Member created.', id: createdUser.user.id });
}

async function updateMember(adminApi: AdminClient, g: Body) {
  if (!isUuid(g.id)) return errorResponse('Invalid member.');
  const { data: current } = await adminApi
    .from('profiles')
    .select('id, username, role, active')
    .eq('id', g.id)
    .maybeSingle();
  if (!current) return errorResponse('Member not found.', 404);

  const updates: Record<string, unknown> = {};

  if (g.username !== undefined) {
    const candidateUsername = normalizeUsername(g.username);
    if (!USERNAME_PATTERN.test(candidateUsername)) {
      return errorResponse('Username must have 3–30 characters using lowercase letters, digits, dots or underscores.');
    }
    if (candidateUsername !== current.username) {
      const { data: other } = await adminApi.from('profiles').select('id').eq('username', candidateUsername).maybeSingle();
      if (other) return errorResponse('This username is already in use.', 409);
      updates.username = candidateUsername;
    }
  }
  if (g.full_name !== undefined) {
    const name = cleanText(g.full_name, 100);
    if (!name) return errorResponse('Full name cannot be empty.');
    updates.full_name = name;
  }
  if (g.phone !== undefined) updates.phone = cleanText(g.phone, 30);
  if (g.emergency_contact_name !== undefined) updates.emergency_contact_name = cleanText(g.emergency_contact_name, 100);
  if (g.emergency_contact_phone !== undefined) updates.emergency_contact_phone = cleanText(g.emergency_contact_phone, 30);
  if (g.role !== undefined) updates.role = sanitizeRole(g.role);
  if (g.active !== undefined) updates.active = g.active === true;

  // Prevent losing the last active administrator
  const noAdminRemaining = current.role === 'admin' && current.active &&
    ((updates.role !== undefined && updates.role !== 'admin') || updates.active === false);
  if (noAdminRemaining) {
    const { count } = await adminApi
      .from('profiles')
      .select('id', { count: 'exact', head: true })
      .eq('role', 'admin')
      .eq('active', true)
      .neq('id', current.id);
    if ((count ?? 0) === 0) return errorResponse('The last active administrator cannot be deactivated or have their role changed.', 409);
  }

  // Update the Auth email and banned status.
  const authUpdates: Record<string, unknown> = {};
  if (updates.username) {
    authUpdates.email = internalEmail(updates.username as string);
    authUpdates.email_confirm = true;
  }
  if (updates.active !== undefined) authUpdates.ban_duration = updates.active ? 'none' : '876000h';
  if (Object.keys(authUpdates).length > 0) {
    const { error } = await adminApi.auth.admin.updateUserById(current.id, authUpdates);
    if (error) return errorResponse('Account could not be updated.', 500);
  }

  if (Object.keys(updates).length > 0) {
    const { error } = await adminApi.from('profiles').update(updates).eq('id', current.id);
    if (error) return errorResponse('Profile could not be updated.', 500);
  }

  if (g.note !== undefined) {
    await adminApi.from('admin_notes').upsert({ user_id: current.id, note: String(g.note ?? '').slice(0, 2000) });
  }

  return jsonResponse({ message: 'Member updated.' });
}

async function setTemporaryPassword(adminApi: AdminClient, g: Body, adminId: string) {
  if (!isUuid(g.id)) return errorResponse('Invalid member.');
  const passwordError = validatePassword(g.temporary_password);
  if (passwordError) return errorResponse(passwordError);

  const { data: profile } = await adminApi.from('profiles').select('id').eq('id', g.id).maybeSingle();
  if (!profile) return errorResponse('Member not found.', 404);

  const { error } = await adminApi.auth.admin.updateUserById(profile.id, { password: String(g.temporary_password) });
  if (error) return errorResponse('Password could not be set.', 500);

  await adminApi.from('profiles').update({ must_change_password: true }).eq('id', profile.id);
  // Complete all pending requests for this member.
  await adminApi
    .from('password_reset_requests')
    .update({ status: 'completed', processed_by: adminId, processed_at: new Date().toISOString() })
    .eq('user_id', profile.id)
    .eq('status', 'pending');

  return jsonResponse({ message: 'Temporary password set. The member will choose a new password at next sign-in.' });
}

async function unlockAccount(adminApi: AdminClient, g: Body) {
  const candidateUsername = normalizeUsername(g.username);
  if (!candidateUsername) return errorResponse('Username is required.');
  await adminApi.from('login_attempts').insert({ username: candidateUsername, ip: null, result: 'unlocked' });
  return jsonResponse({ message: 'Account unlocked.' });
}

async function rejectRequest(adminApi: AdminClient, g: Body, adminId: string) {
  if (!isUuid(g.request_id)) return errorResponse('Invalid request.');
  const { error } = await adminApi
    .from('password_reset_requests')
    .update({ status: 'rejected', processed_by: adminId, processed_at: new Date().toISOString() })
    .eq('id', g.request_id)
    .eq('status', 'pending');
  if (error) return errorResponse('Request could not be updated.', 500);
  return jsonResponse({ message: 'Request rejected.' });
}

// Permanently delete a member. Deleting the Auth account cascades to the profile
// and related bookings, attendance, penalties, cancellation requests, notifications, and admin notes
// in the database. Remove profile photos separately from storage.
async function deleteMember(adminApi: AdminClient, g: Body, adminId: string) {
  if (!isUuid(g.id)) return errorResponse('Invalid member.');
  if (g.id === adminId) return errorResponse('You cannot delete your own account.', 409);

  const { data: target } = await adminApi
    .from('profiles')
    .select('id, full_name, role, active')
    .eq('id', g.id)
    .maybeSingle();
  if (!target) return errorResponse('Member not found.', 404);

  if (target.role === 'admin' && target.active) {
    const { count } = await adminApi
      .from('profiles')
      .select('id', { count: 'exact', head: true })
      .eq('role', 'admin')
      .eq('active', true)
      .neq('id', target.id);
    if ((count ?? 0) === 0) return errorResponse('The last active administrator cannot be deleted.', 409);
  }

  // Reassign all classes, including past classes, before deleting their instructor.
  const { count: classCount } = await adminApi
    .from('classes')
    .select('id', { count: 'exact', head: true })
    .eq('instructor_id', target.id);
  if (classCount) {
    return errorResponse(`${target.full_name} is the instructor for ${classCount} classes. Reassign those classes first.`, 409);
  }

  // Profile photos.
  const { data: files } = await adminApi.storage.from('profile-photos').list(target.id);
  if (files && files.length > 0) {
    await adminApi.storage.from('profile-photos').remove(files.map((d) => `${target.id}/${d.name}`));
  }

  const { error } = await adminApi.auth.admin.deleteUser(target.id);
  if (error) return errorResponse('Member could not be deleted. Please try again.', 500);
  return jsonResponse({ message: `${target.full_name} was permanently deleted.` });
}
