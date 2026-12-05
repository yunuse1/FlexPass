-- Stage 2: instructor role, classes, booking requests and approval, cancellation rules, manual attendance, and settings
--
-- A session is a class on a date. Weekly occurrences are not stored as separate rows.
-- Rule-based actions such as booking, approval, and cancellation use database
-- functions (RPC) that check authorization; the browser cannot write these tables directly.

-- ============================================================
-- 1) INSTRUCTOR ROLE
-- ============================================================
alter table public.profiles drop constraint profiles_role_check;
alter table public.profiles add constraint profiles_role_check check (role in ('member', 'instructor', 'admin'));

-- Is the caller an active instructor or administrator?
create function public.is_instructor_or_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.profiles
    where id = (select auth.uid()) and role in ('instructor', 'admin') and active
  );
$$;

-- Instructors also see all member information and administrator notes.
drop policy profiles_read on public.profiles;
create policy profiles_read on public.profiles
  for select to authenticated
  using (id = (select auth.uid()) or (select public.is_instructor_or_admin()));

drop policy admin_notes_read on public.admin_notes;
create policy admin_notes_read on public.admin_notes
  for select to authenticated
  using ((select public.is_instructor_or_admin()));

-- ============================================================
-- 2) SETTINGS (single row)
-- ============================================================
create table public.settings (
  id boolean primary key default true check (id),
  cancel_days_before smallint not null default 1 check (cancel_days_before between 0 and 14),
  cancel_cutoff_time time not null default '20:00',
  whatsapp_link text check (whatsapp_link is null or whatsapp_link ~ '^https://'),
  updated_at timestamptz not null default now()
);
insert into public.settings default values;

create trigger settings_updated_at
  before update on public.settings
  for each row execute function public.set_updated_at();

-- ============================================================
-- 3) CLASSES
-- ============================================================
create table public.classes (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 80),
  instructor_id uuid not null references public.profiles (id),
  weekday smallint not null check (weekday between 1 and 7), -- 1 = Monday ... 7 = Sunday
  start_time time not null,
  end_time time not null,
  capacity int check (capacity is null or capacity between 1 and 500), -- null means unlimited
  active boolean not null default true,
  created_by uuid references public.profiles (id) on delete set null default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint class_time_order check (end_time > start_time)
);

create trigger classes_updated_at
  before update on public.classes
  for each row execute function public.set_updated_at();

-- ============================================================
-- 4) BOOKINGS (requests)
-- ============================================================
create table public.bookings (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null references public.classes (id),
  member_id uuid not null references public.profiles (id),
  booking_type text not null check (booking_type in ('weekly', 'single')),
  session_date date,             -- only for single bookings: session date
  start_date date,  -- only for approved weekly bookings: first valid session
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  created_at timestamptz not null default now(),
  decided_by uuid references public.profiles (id) on delete set null,
  decided_at timestamptz,
  cancelled_by uuid references public.profiles (id) on delete set null,
  cancelled_at timestamptz,
  constraint booking_date_type check ((booking_type = 'single') = (session_date is not null))
);

-- A member has at most one open weekly booking per class or one open single booking per session date.
create unique index bookings_open_weekly_uk on public.bookings (class_id, member_id)
  where booking_type = 'weekly' and status in ('pending', 'approved');
create unique index bookings_open_single_uk on public.bookings (class_id, member_id, session_date)
  where booking_type = 'single' and status in ('pending', 'approved');
create index bookings_class_status_idx on public.bookings (class_id, status);
create index bookings_member_idx on public.bookings (member_id, status);

-- A weekly member cannot-attend notice for this week.
create table public.booking_exceptions (
  booking_id uuid not null references public.bookings (id) on delete cascade,
  session_date date not null,
  created_at timestamptz not null default now(),
  primary key (booking_id, session_date)
);

-- ============================================================
-- 5) ATTENDANCE (manual and administrator only; QR is added in Stage 3)
-- ============================================================
create table public.attendance (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null references public.classes (id),
  session_date date not null,
  member_id uuid not null references public.profiles (id),
  source text not null default 'manual' check (source in ('manual', 'qr')),
  added_by uuid references public.profiles (id) on delete set null default auth.uid(),
  created_at timestamptz not null default now(),
  constraint attendance_unique unique (class_id, session_date, member_id)
);
create index attendance_member_idx on public.attendance (member_id);

-- ============================================================
-- 6) TIME HELPERS (Europe/Istanbul)
-- ============================================================

-- Start time of a session.
create function public.session_starts_at(p_session_date date, p_time time)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select (p_session_date + p_time) at time zone 'Europe/Istanbul';
$$;

-- Last time a member can cancel an approved booking (for example, 20:00 one day before).
create function public.cancellation_deadline_at(p_session_date date)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select ((p_session_date - a.cancel_days_before) + a.cancel_cutoff_time) at time zone 'Europe/Istanbul'
  from public.settings a;
$$;

-- Date of the next class session that has not started.
create function public.next_session_date(p_weekday smallint, p_start_time time)
returns date
language plpgsql
stable
set search_path = ''
as $$
declare
  v_today date := (now() at time zone 'Europe/Istanbul')::date;
  v_session_date date;
begin
  v_session_date := v_today + ((p_weekday - extract(isodow from v_today)::int + 7) % 7);
  if public.session_starts_at(v_session_date, p_start_time) <= now() then
    v_session_date := v_session_date + 7;
  end if;
  return v_session_date;
end;
$$;

-- ============================================================
-- 7) CAPACITY AND AVAILABILITY
-- ============================================================

-- Number of approved members in a session.
create function public.session_occupancy(p_class_id uuid, p_session_date date)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select (
    (select count(*) from public.bookings k
      where k.class_id = p_class_id and k.status = 'approved' and k.booking_type = 'single' and k.session_date = p_session_date)
    +
    (select count(*) from public.bookings k
      where k.class_id = p_class_id and k.status = 'approved' and k.booking_type = 'weekly'
        and k.start_date <= p_session_date
        and not exists (select 1 from public.booking_exceptions i where i.booking_id = k.id and i.session_date = p_session_date))
  )::int;
$$;

-- Is there capacity for a new booking?
--   single: the selected date must have capacity
--   weekly: the continuing weekly count must be below capacity AND
--               each session with single bookings after p_session_date must have capacity
create function public.has_capacity(p_class_id uuid, p_booking_type text, p_session_date date)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_capacity int;
  v_weekly int;
begin
  select capacity into v_capacity from public.classes where id = p_class_id;
  if v_capacity is null then
    return true;
  end if;

  if p_booking_type = 'single' then
    return public.session_occupancy(p_class_id, p_session_date) < v_capacity;
  end if;

  select count(*) into v_weekly from public.bookings
  where class_id = p_class_id and status = 'approved' and booking_type = 'weekly';
  if v_weekly >= v_capacity then
    return false;
  end if;

  return not exists (
    select 1
    from (select distinct session_date from public.bookings
          where class_id = p_class_id and status = 'approved' and booking_type = 'single' and session_date >= p_session_date) t
    where public.session_occupancy(p_class_id, t.session_date) >= v_capacity
  );
end;
$$;

-- ============================================================
-- 8) CALLER CHECK (used only by other functions)
-- ============================================================
create function public.caller_profile()
returns public.profiles
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.profiles;
begin
  select * into v from public.profiles where id = auth.uid();
  if v.id is null or not v.active then
    raise exception 'Your session has expired. Please sign in again.';
  end if;
  if v.must_change_password then
    raise exception 'Change your password before continuing.';
  end if;
  return v;
end;
$$;

-- Validate that the session date matches the class.
create function public.validate_session_date(p_class public.classes, p_session_date date)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if p_session_date is null or extract(isodow from p_session_date)::int <> p_class.weekday then
    raise exception 'This class does not run on that date.';
  end if;
  if public.session_starts_at(p_session_date, p_class.start_time) <= now() then
    raise exception 'This class has already started.';
  end if;
  if p_session_date > (now() at time zone 'Europe/Istanbul')::date + 62 then
    raise exception 'Bookings can be made at most two months ahead.';
  end if;
end;
$$;

-- ============================================================
-- 9) BOOKING ACTIONS (RPC)
-- ============================================================

-- A member requests a booking. p_booking_type is weekly or single; single requires p_session_date.
create function public.request_booking(p_class_id uuid, p_booking_type text, p_session_date date default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_class public.classes;
  v_id uuid;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'member' then
    raise exception 'Only members can book classes.';
  end if;

  select * into v_class from public.classes where id = p_class_id for update;
  if v_class.id is null or not v_class.active then
    raise exception 'Class not found.';
  end if;

  if p_booking_type = 'single' then
    perform public.validate_session_date(v_class, p_session_date);
    if exists (
      select 1 from public.bookings
      where class_id = p_class_id and member_id = v_me.id and status in ('pending', 'approved')
        and (booking_type = 'weekly' or session_date = p_session_date)
    ) then
      raise exception 'You already have a booking or pending request for this class.';
    end if;
    if not public.has_capacity(p_class_id, 'single', p_session_date) then
      raise exception 'Class is full.';
    end if;
    insert into public.bookings (class_id, member_id, booking_type, session_date)
    values (p_class_id, v_me.id, 'single', p_session_date)
    returning id into v_id;

  elsif p_booking_type = 'weekly' then
    if exists (
      select 1 from public.bookings
      where class_id = p_class_id and member_id = v_me.id and booking_type = 'weekly' and status in ('pending', 'approved')
    ) then
      raise exception 'You already have a weekly booking or pending request for this class.';
    end if;
    if not public.has_capacity(p_class_id, 'weekly', public.next_session_date(v_class.weekday, v_class.start_time)) then
      raise exception 'Class is full.';
    end if;
    insert into public.bookings (class_id, member_id, booking_type)
    values (p_class_id, v_me.id, 'weekly')
    returning id into v_id;

  else
    raise exception 'Invalid booking type.';
  end if;

  return v_id;
end;
$$;

-- An instructor or administrator approves (true) or rejects (false) a request.
create function public.decide_booking(p_booking_id uuid, p_approve boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_class_id uuid;
  v_class public.classes;
  v_booking public.bookings;
  v_start date;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;

  -- Use the same lock order everywhere: class first, then booking.
  select class_id into v_class_id from public.bookings where id = p_booking_id;
  if v_class_id is null then
    raise exception 'Request not found.';
  end if;
  select * into v_class from public.classes where id = v_class_id for update;
  select * into v_booking from public.bookings where id = p_booking_id for update;

  if v_booking.status <> 'pending' then
    raise exception 'This request has already been decided.';
  end if;

  if not p_approve then
    update public.bookings
    set status = 'rejected', decided_by = v_me.id, decided_at = now()
    where id = p_booking_id;
    return;
  end if;

  if not v_class.active then
    raise exception 'This class is no longer active.';
  end if;

  if v_booking.booking_type = 'single' then
    if public.session_starts_at(v_booking.session_date, v_class.start_time) <= now() then
      raise exception 'This class has already started.';
    end if;
    if not public.has_capacity(v_class.id, 'single', v_booking.session_date) then
      raise exception 'Session full; this request cannot be approved.';
    end if;
    update public.bookings
    set status = 'approved', decided_by = v_me.id, decided_at = now()
    where id = p_booking_id;
  else
    v_start := public.next_session_date(v_class.weekday, v_class.start_time);
    if not public.has_capacity(v_class.id, 'weekly', v_start) then
      raise exception 'Session full; this request cannot be approved.';
    end if;
    update public.bookings
    set status = 'approved', start_date = v_start, decided_by = v_me.id, decided_at = now()
    where id = p_booking_id;
    -- A weekly booking supersedes the member's future single bookings in that class.
    update public.bookings
    set status = 'cancelled', cancelled_by = v_me.id, cancelled_at = now()
    where class_id = v_class.id and member_id = v_booking.member_id and booking_type = 'single'
      and status in ('pending', 'approved') and session_date >= v_start;
  end if;
end;
$$;

-- Cancel a booking.
--   A member can withdraw a pending request at any time, cancel an approved single booking until the deadline,
--        or leave a weekly booking at any time (immediately ending all future weeks).
--   An instructor or administrator can cancel any booking at any time.
-- Return true when the member should also notify the WhatsApp support line.
create function public.cancel_booking(p_booking_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_booking public.bookings;
  v_authorized boolean;
begin
  v_me := public.caller_profile();
  v_authorized := v_me.role in ('instructor', 'admin');

  select * into v_booking from public.bookings where id = p_booking_id for update;
  if v_booking.id is null or (v_booking.member_id <> v_me.id and not v_authorized) then
    raise exception 'Booking not found.';
  end if;
  if v_booking.status not in ('pending', 'approved') then
    raise exception 'This booking is already closed.';
  end if;

  if v_booking.status = 'approved' and v_booking.booking_type = 'single' and not v_authorized
     and now() > public.cancellation_deadline_at(v_booking.session_date) then
    raise exception 'The cancellation deadline has passed. Contact your instructor or the WhatsApp support line.';
  end if;

  update public.bookings
  set status = 'cancelled', cancelled_by = v_me.id, cancelled_at = now()
  where id = p_booking_id;

  return v_booking.status = 'approved' and v_booking.member_id = v_me.id;
end;
$$;

-- A weekly member reports that they cannot attend one week before the cancellation deadline.
create function public.cannot_attend_this_week(p_booking_id uuid, p_session_date date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_booking public.bookings;
  v_class public.classes;
begin
  v_me := public.caller_profile();
  select * into v_booking from public.bookings where id = p_booking_id;
  if v_booking.id is null or v_booking.member_id <> v_me.id then
    raise exception 'Booking not found.';
  end if;
  if v_booking.booking_type <> 'weekly' or v_booking.status <> 'approved' then
    raise exception 'This action requires an approved weekly booking.';
  end if;
  select * into v_class from public.classes where id = v_booking.class_id;
  perform public.validate_session_date(v_class, p_session_date);
  if p_session_date < v_booking.start_date then
    raise exception 'Your booking has not started on this date.';
  end if;
  if now() > public.cancellation_deadline_at(p_session_date) then
    raise exception 'The cancellation deadline has passed. Contact your instructor or the WhatsApp support line.';
  end if;

  insert into public.booking_exceptions (booking_id, session_date) values (p_booking_id, p_session_date)
  on conflict do nothing;
  return true;
end;
$$;

-- Undo a cannot-attend notice if the class has not started and capacity remains.
create function public.undo_cannot_attend(p_booking_id uuid, p_session_date date)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_booking public.bookings;
  v_class public.classes;
begin
  v_me := public.caller_profile();
  select * into v_booking from public.bookings where id = p_booking_id;
  if v_booking.id is null or v_booking.member_id <> v_me.id or v_booking.status <> 'approved' then
    raise exception 'Booking not found.';
  end if;
  select * into v_class from public.classes where id = v_booking.class_id for update;
  if public.session_starts_at(p_session_date, v_class.start_time) <= now() then
    raise exception 'This class has already started.';
  end if;
  if v_class.capacity is not null and public.session_occupancy(v_class.id, p_session_date) >= v_class.capacity then
    raise exception 'The class filled up; this cannot be undone.';
  end if;
  delete from public.booking_exceptions where booking_id = p_booking_id and session_date = p_session_date;
end;
$$;

-- Delete a class, or deactivate it if it has booking or attendance history. Return deleted or inactive.
create function public.delete_class(p_class_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;
  if not exists (select 1 from public.classes where id = p_class_id) then
    raise exception 'Class not found.';
  end if;
  if exists (select 1 from public.bookings where class_id = p_class_id)
     or exists (select 1 from public.attendance where class_id = p_class_id) then
    update public.classes set active = false where id = p_class_id;  -- the trigger cancels open bookings
    return 'inactive';
  end if;
  delete from public.classes where id = p_class_id;
  return 'deleted';
end;
$$;

-- ============================================================
-- 10) LISTS (RPC)
-- ============================================================

-- Sessions in the date range, with instructor name, occupancy, and the caller's booking status.
-- Members see only the instructor's name because they have no access to the profiles table.
create function public.session_list(p_start_date date, p_end_date date)
returns table (
  class_id uuid,
  class_name text,
  instructor_id uuid,
  instructor_name text,
  session_date date,
  start_time time,
  end_time time,
  capacity int,
  occupancy int,
  starts_at timestamptz,
  cancel_deadline_at timestamptz,
  booking_id uuid,
  booking_type text,
  booking_status text,
  cannot_attend boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
begin
  v_me := public.caller_profile();
  if p_end_date < p_start_date or p_end_date - p_start_date > 62 then
    raise exception 'Invalid session date range.';
  end if;

  return query
  select
    d.id, d.name, d.instructor_id, h.full_name, g.t::date, d.start_time, d.end_time, d.capacity,
    public.session_occupancy(d.id, g.t::date),
    public.session_starts_at(g.t::date, d.start_time),
    public.cancellation_deadline_at(g.t::date),
    k.id, k.booking_type, k.status,
    (k.id is not null and exists (select 1 from public.booking_exceptions i where i.booking_id = k.id and i.session_date = g.t::date))
  from generate_series(p_start_date::timestamp, p_end_date::timestamp, interval '1 day') g(t)
  join public.classes d on d.active and d.weekday = extract(isodow from g.t)::int
  join public.profiles h on h.id = d.instructor_id
  left join lateral (
    select k2.* from public.bookings k2
    where k2.class_id = d.id and k2.member_id = v_me.id and k2.status in ('pending', 'approved')
      and (
        (k2.booking_type = 'single' and k2.session_date = g.t::date)
        or (k2.booking_type = 'weekly' and (k2.status = 'pending' or k2.start_date <= g.t::date))
      )
    order by (k2.status = 'approved') desc, (k2.booking_type = 'single') desc
    limit 1
  ) k on true
  order by g.t, d.start_time;
end;
$$;

-- Approved participants in a session (for instructors and administrators).
create function public.session_participants(p_class_id uuid, p_session_date date)
returns table (booking_id uuid, member_id uuid, username text, full_name text, phone text, booking_type text, cannot_attend boolean, attended boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;

  return query
  select k.id, p.id, p.username, p.full_name, p.phone, k.booking_type,
         exists (select 1 from public.booking_exceptions i where i.booking_id = k.id and i.session_date = p_session_date),
         exists (select 1 from public.attendance y where y.class_id = p_class_id and y.session_date = p_session_date and y.member_id = p.id)
  from public.bookings k
  join public.profiles p on p.id = k.member_id
  where k.class_id = p_class_id and k.status = 'approved'
    and ((k.booking_type = 'single' and k.session_date = p_session_date) or (k.booking_type = 'weekly' and k.start_date <= p_session_date))
  order by p.full_name;
end;
$$;

-- ============================================================
-- 11) TRIGGERS
-- ============================================================

-- The class instructor must be an active instructor or administrator.
create function public.check_class_instructor()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.profiles where id = new.instructor_id and role in ('instructor', 'admin') and active
  ) then
    raise exception 'The selected person is not an active instructor or administrator.';
  end if;
  return new;
end;
$$;

create trigger classes_instructor_check
  before insert or update of instructor_id on public.classes
  for each row execute function public.check_class_instructor();

-- Deactivating a class cancels open bookings; changing its weekday cancels future single bookings.
create function public.class_changed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.active and not new.active then
    update public.bookings
    set status = 'cancelled', cancelled_by = auth.uid(), cancelled_at = now()
    where class_id = new.id and status in ('pending', 'approved');
  elsif new.weekday <> old.weekday then
    update public.bookings
    set status = 'cancelled', cancelled_by = auth.uid(), cancelled_at = now()
    where class_id = new.id and booking_type = 'single' and status in ('pending', 'approved')
      and session_date >= (now() at time zone 'Europe/Istanbul')::date;
  end if;
  return new;
end;
$$;

create trigger classes_changed
  after update on public.classes
  for each row execute function public.class_changed();

-- Deactivating a member or changing them to staff cancels open class bookings.
create function public.profile_changed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (old.active and not new.active) or (old.role = 'member' and new.role <> 'member') then
    update public.bookings
    set status = 'cancelled', cancelled_by = auth.uid(), cancelled_at = now()
    where member_id = new.id and status in ('pending', 'approved');
  end if;
  return new;
end;
$$;

create trigger profiles_changed
  after update of active, role on public.profiles
  for each row execute function public.profile_changed();

-- Attendance date must match the class weekday.
create function public.attendance_check()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.classes where id = new.class_id and weekday = extract(isodow from new.session_date)::int
  ) then
    raise exception 'This class does not run on that date.';
  end if;
  return new;
end;
$$;

create trigger attendance_date_check
  before insert on public.attendance
  for each row execute function public.attendance_check();

-- ============================================================
-- 12) PERMISSIONS AND RLS
-- ============================================================
alter table public.settings enable row level security;
alter table public.classes enable row level security;
alter table public.bookings enable row level security;
alter table public.booking_exceptions enable row level security;
alter table public.attendance enable row level security;

revoke all on public.settings, public.classes, public.bookings, public.booking_exceptions, public.attendance
  from anon, authenticated;

grant select on public.settings, public.classes, public.bookings, public.booking_exceptions, public.attendance
  to authenticated;
grant update (cancel_days_before, cancel_cutoff_time, whatsapp_link) on public.settings to authenticated;
grant insert (name, instructor_id, weekday, start_time, end_time, capacity) on public.classes to authenticated;
grant update (name, instructor_id, weekday, start_time, end_time, capacity, active) on public.classes to authenticated;
grant insert (class_id, session_date, member_id) on public.attendance to authenticated;
grant delete on public.attendance to authenticated;

-- settings: everyone reads; only administrators update
create policy settings_read on public.settings for select to authenticated using (true);
create policy settings_update on public.settings for update to authenticated
  using ((select public.is_admin())) with check ((select public.is_admin()));

-- classes: members see active classes; staff see all and can add or edit
create policy classes_read on public.classes for select to authenticated
  using (active or (select public.is_instructor_or_admin()));
create policy classes_insert on public.classes for insert to authenticated
  with check ((select public.is_instructor_or_admin()));
create policy classes_update on public.classes for update to authenticated
  using ((select public.is_instructor_or_admin())) with check ((select public.is_instructor_or_admin()));

-- bookings: members see their own; staff see all. Writes are through RPC only.
create policy bookings_read on public.bookings for select to authenticated
  using (member_id = (select auth.uid()) or (select public.is_instructor_or_admin()));

create policy booking_exceptions_read on public.booking_exceptions for select to authenticated
  using (
    (select public.is_instructor_or_admin())
    or exists (select 1 from public.bookings k where k.id = booking_id and k.member_id = (select auth.uid()))
  );

-- attendance: members see their own; staff see all; only administrators add or delete
create policy attendance_read on public.attendance for select to authenticated
  using (member_id = (select auth.uid()) or (select public.is_instructor_or_admin()));
create policy attendance_insert on public.attendance for insert to authenticated
  with check ((select public.is_admin()));
create policy attendance_delete on public.attendance for delete to authenticated
  using ((select public.is_admin()));

-- Function permissions: revoke broadly, then grant only browser callable functions.
revoke all on function
  public.is_instructor_or_admin(),
  public.session_starts_at(date, time),
  public.cancellation_deadline_at(date),
  public.next_session_date(smallint, time),
  public.session_occupancy(uuid, date),
  public.has_capacity(uuid, text, date),
  public.caller_profile(),
  public.validate_session_date(public.classes, date),
  public.request_booking(uuid, text, date),
  public.decide_booking(uuid, boolean),
  public.cancel_booking(uuid),
  public.cannot_attend_this_week(uuid, date),
  public.undo_cannot_attend(uuid, date),
  public.delete_class(uuid),
  public.session_list(date, date),
  public.session_participants(uuid, date),
  public.check_class_instructor(),
  public.class_changed(),
  public.profile_changed(),
  public.attendance_check()
from public, anon, authenticated;

grant execute on function
  public.is_instructor_or_admin(),
  public.request_booking(uuid, text, date),
  public.decide_booking(uuid, boolean),
  public.cancel_booking(uuid),
  public.cannot_attend_this_week(uuid, date),
  public.undo_cannot_attend(uuid, date),
  public.delete_class(uuid),
  public.session_list(date, date),
  public.session_participants(uuid, date)
to authenticated;
