// Shared helpers for Edge Functions.
// Supabase supplies SUPABASE_URL, SUPABASE_ANON_KEY, and SUPABASE_SERVICE_ROLE_KEY
// to the function environment; do not put them in code or the repository.
import { createClient, SupabaseClient } from 'npm:@supabase/supabase-js@2.49.4';

export const CORS_HEADERS = {
  // If ALLOWED_ORIGIN is set, allow only that origin; otherwise allow '*'.
  'Access-Control-Allow-Origin': Deno.env.get('ALLOWED_ORIGIN') || '*',
  'Vary': 'Origin',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

export function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status: status,
    headers: { ...CORS_HEADERS, 'Content-Type': 'application/json' },
  });
}

export function errorResponse(message: string, status = 400): Response {
  return jsonResponse({ error: message }, status);
}

// Privileged service_role client for server use only.
export function adminClient(): SupabaseClient {
  return createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
    { auth: { persistSession: false, autoRefreshToken: false } },
  );
}

// Anonymous client for sign-in; service_role is not used to sign in.
export function anonClient(): SupabaseClient {
  return createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_ANON_KEY')!,
    { auth: { persistSession: false, autoRefreshToken: false } },
  );
}

export const USERNAME_PATTERN = /^[a-z0-9._]{3,30}$/;
export const MIN_PASSWORD_LENGTH = 8;

export function normalizeUsername(input: unknown): string {
  return String(input ?? '').trim().toLowerCase();
}

// Internal email address, never shown to the user.
export function internalEmail(username: string): string {
  return `${username}@members.flexpass`;
}

export function clientIp(req: Request): string | null {
  const xff = req.headers.get('x-forwarded-for');
  if (xff) return xff.split(',')[0].trim();
  return req.headers.get('cf-connecting-ip') ?? req.headers.get('x-real-ip');
}

export async function readJsonBody(req: Request): Promise<Record<string, unknown> | null> {
  try {
    const g = await req.json();
    return g && typeof g === 'object' ? g as Record<string, unknown> : null;
  } catch {
    return null;
  }
}

export function bearerToken(req: Request): string | null {
  const authorizationHeader = req.headers.get('authorization') ?? '';
  const m = authorizationHeader.match(/^Bearer\s+(.+)$/i);
  return m ? m[1] : null;
}

// Verify the caller session on the server and return the active profile.
export async function callerProfile(req: Request, adminApi: SupabaseClient) {
  const token = bearerToken(req);
  if (!token) return null;
  const { data, error } = await adminApi.auth.getUser(token);
  if (error || !data.user) return null;
  const { data: profile } = await adminApi
    .from('profiles')
    .select('id, username, role, active')
    .eq('id', data.user.id)
    .maybeSingle();
  if (!profile || !profile.active) return null;
  return profile as { id: string; username: string; role: string; active: boolean };
}

// Return null unless the caller is an active administrator.
export async function verifyAdmin(req: Request, adminApi: SupabaseClient) {
  const profile = await callerProfile(req, adminApi);
  return profile && profile.role === 'admin' ? profile : null;
}
