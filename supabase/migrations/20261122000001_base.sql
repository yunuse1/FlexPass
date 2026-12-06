-- Stage 1: base tables, helper functions, and RLS rules.
-- Most writes are made by Edge Functions using service_role.

-- ============================================================
-- 1) PROFILES
-- ============================================================
create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  username text not null,
  full_name text not null,
  phone text,
  emergency_contact_name text,
  emergency_contact_phone text,
  role text not null default 'member' check (role in ('member', 'admin')),
  active boolean not null default true,
  must_change_password boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint username_format check (username ~ '^[a-z0-9._]{3,30}$')
);

create unique index profiles_username_uk on public.profiles (username);

-- ============================================================
-- 2) ADMINISTRATOR NOTES (separate so members cannot see their own notes)
-- ============================================================
create table public.admin_notes (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  note text not null default '',
  updated_at timestamptz not null default now()
);

-- ============================================================
-- 3) PASSWORD RESET REQUESTS
-- ============================================================
create table public.password_reset_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles (id) on delete set null,
  entered_username text not null,
  status text not null default 'pending' check (status in ('pending', 'completed', 'rejected')),
  created_at timestamptz not null default now(),
  processed_by uuid references public.profiles (id) on delete set null,
  processed_at timestamptz
);

create index password_reset_requests_status_idx on public.password_reset_requests (status, created_at desc);

-- ============================================================
-- 4) LOGIN ATTEMPTS (for the failed attempt limit)
-- ============================================================
create table public.login_attempts (
  id bigint generated always as identity primary key,
  username text not null,
  ip text,
  result text not null check (result in ('success', 'failed', 'unlocked')),
  attempted_at timestamptz not null default now()
);

create index login_attempts_username_time_idx on public.login_attempts (username, attempted_at desc);
create index login_attempts_ip_time_idx on public.login_attempts (ip, attempted_at desc);

-- ============================================================
-- 5) HELPER FUNCTIONS
-- ============================================================

-- Automatically updates the updated_at column.
create function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create trigger profiles_updated_at
  before update on public.profiles
  for each row execute function public.set_updated_at();

create trigger admin_notes_updated_at
  before update on public.admin_notes
  for each row execute function public.set_updated_at();

-- Is the caller an active administrator? Used by RLS.
create function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles
    where id = (select auth.uid())
      and role = 'admin'
      and active
  );
$$;

-- If a username is locked, return the lock end time; otherwise return null.
-- Rule: five failed attempts in the last 15 minutes after the latest success or unlock.
-- Only an Edge Function using service_role calls this.
create function public.lockout_ends_at(p_username text)
returns timestamptz
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_reset timestamptz;
  v_count int;
  v_first_error timestamptz;
begin
  select max(attempted_at) into v_reset
  from public.login_attempts
  where username = p_username
    and result in ('success', 'unlocked');

  select count(*), min(attempted_at) into v_count, v_first_error
  from (
    select attempted_at
    from public.login_attempts
    where username = p_username
      and result = 'failed'
      and attempted_at > now() - interval '15 minutes'
      and attempted_at > coalesce(v_reset, '-infinity'::timestamptz)
    order by attempted_at desc
    limit 5
  ) s;

  if v_count >= 5 then
    -- The lock ends 15 minutes after the fifth failed attempt.
    return (select max(attempted_at) from (
      select attempted_at
      from public.login_attempts
      where username = p_username
        and result = 'failed'
        and attempted_at > now() - interval '15 minutes'
        and attempted_at > coalesce(v_reset, '-infinity'::timestamptz)
      order by attempted_at desc
      limit 5
    ) t) + interval '15 minutes';
  end if;

  return null;
end;
$$;

-- ============================================================
-- 6) PERMISSIONS AND RLS
-- ============================================================
alter table public.profiles enable row level security;
alter table public.admin_notes enable row level security;
alter table public.password_reset_requests enable row level security;
alter table public.login_attempts enable row level security;

-- Revoke broad default permissions and grant only what is needed.
revoke all on public.profiles from anon, authenticated;
revoke all on public.admin_notes from anon, authenticated;
revoke all on public.password_reset_requests from anon, authenticated;
revoke all on public.login_attempts from anon, authenticated;

grant select on public.profiles to authenticated;
grant select on public.admin_notes to authenticated;
grant select on public.password_reset_requests to authenticated;
-- login_attempts: no browser access, only service_role.

-- Only service_role can call lockout_ends_at.
revoke all on function public.lockout_ends_at(text) from public, anon, authenticated;
revoke all on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

-- profiles: members read their own row; administrators read all. No write policy.
create policy profiles_read on public.profiles
  for select to authenticated
  using (id = (select auth.uid()) or (select public.is_admin()));

-- admin_notes: administrators read only.
create policy admin_notes_read on public.admin_notes
  for select to authenticated
  using ((select public.is_admin()));

-- password_reset_requests: administrators read only.
create policy password_reset_requests_read on public.password_reset_requests
  for select to authenticated
  using ((select public.is_admin()));

-- login_attempts: no policy means no browser access.
