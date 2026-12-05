import { supabase, invokeFunction } from './supabase.js';
import { loadClassTypes } from './class-helpers.js';

export const PAGES = {
  login: '/index.html',
  home: '/home.html',
  changePassword: '/change-password.html',
  privacy: '/privacy.html',
  profile: '/profile.html',
  checkIn: '/check-in.html',
  myAttendance: '/my-attendance.html',
  myPenaltyPoints: '/my-penalty-points.html',
  penalties: '/management/penalties.html',
  classes: '/classes.html',
  myBookingStatus: '/my-booking-status.html',
  myClasses: '/my-classes.html',
  approvals: '/management/approvals.html',
  classManagement: '/management/classes.html',
  attendance: '/admin/attendance.html',
  settings: '/admin/settings.html',
  adminMembers: '/admin/members.html',
  adminRequests: '/admin/requests.html',
  myMembership: '/my-membership.html',
  dashboard: '/admin/dashboard.html',
  plans: '/admin/plans.html',
};

export const ROLE_LABELS = { member: 'Member', instructor: 'Instructor', admin: 'Administrator' };

function redirect(address) {
  window.location.replace(address);
}

const RETURN_KEY = 'flexpass-return';
function saveReturnUrl() {
  try {
    sessionStorage.setItem(RETURN_KEY, window.location.pathname + window.location.search);
  } catch {
  }
}
export function takeReturnUrl() {
  try {
    const d = sessionStorage.getItem(RETURN_KEY);
    sessionStorage.removeItem(RETURN_KEY);
    if (d && d.startsWith('/') && !d.startsWith('//')) return d;
  } catch {
  }
  return null;
}

export async function login(username, password) {
  const result = await invokeFunction('login', { username: username, password });
  if (result.error) return result;
  const { error } = await supabase.auth.setSession(result.session);
  if (error) return { error: 'Could not start the session. Please try again.' };
  return { must_change_password: result.must_change_password };
}

function clearLocalSession() {
  try {
    Object.keys(localStorage)
      .filter((key) => key.startsWith('sb-') && key.includes('-auth-token'))
      .forEach((key) => localStorage.removeItem(key));
  } catch {
  }
}

async function endSession() {
  const timeout = new Promise((r) => setTimeout(r, 3000));
  await Promise.race([supabase.auth.signOut().catch(() => {}), timeout]);
  clearLocalSession();
}

export async function logout() {
  await endSession();
  redirect(PAGES.login);
}

export async function getProfile() {
  const { data: { session } } = await supabase.auth.getSession();
  if (!session) return null;
  const { data, error } = await supabase
    .from('profiles')
    .select('id, username, full_name, role, active, must_change_password, privacy_consent_at, location_consent')
    .eq('id', session.user.id)
    .maybeSingle();
  if (error) return null;
  return data;
}

export async function guardPage(options = {}) {
  // The class types do not depend on the profile: request them in parallel (one round trip less on slow links).
  const { data: { session } } = await supabase.auth.getSession();
  const types = session ? loadClassTypes() : Promise.resolve();
  const profile = await getProfile();
  if (!profile || !profile.active) {
    if (!profile) saveReturnUrl();
    await endSession();
    redirect(PAGES.login);
    return null;
  }
  if (profile.must_change_password && !options.passwordPage) {
    redirect(PAGES.changePassword);
    return null;
  }
  if (!profile.privacy_consent_at && !options.passwordPage) {
    saveReturnUrl();
    redirect(PAGES.privacy);
    return null;
  }
  const roles = options.admin ? ['admin'] : options.roles;
  if (roles && !roles.includes(profile.role)) {
    redirect(PAGES.home);
    return null;
  }
  await types;
  return profile;
}

export async function redirectIfSignedIn() {
  const profile = await getProfile();
  if (!profile || !profile.active) return;
  if (profile.must_change_password) return redirect(PAGES.changePassword);
  if (!profile.privacy_consent_at) return redirect(PAGES.privacy);
  redirect(takeReturnUrl() ?? PAGES.home);
}
