-- Extra features:
--   1) Member deletion cascades to bookings, attendance, penalties, and notifications.
--   2) Capacity is 0-50; zero prevents self-booking but staff can add members.
--   3) Class details visible to members: defaults plus per-session overrides.
--   4) Instructor note per class date, visible in the completed classes list.
--   5) Cancellation requests cover approved bookings and inability to attend; a note and staff approval are required.

-- ============================================================
-- 1) MEMBER DELETION: remove related records with the member.
-- ============================================================
alter table public.bookings drop constraint bookings_member_id_fkey;
alter table public.bookings add constraint bookings_member_id_fkey
  foreign key (member_id) references public.profiles (id) on delete cascade;
alter table public.attendance drop constraint attendance_member_id_fkey;
alter table public.attendance add constraint attendance_member_id_fkey
  foreign key (member_id) references public.profiles (id) on delete cascade;

-- ============================================================
-- 2) CAPACITY 0-50 (zero closes member self-booking)
-- ============================================================
alter table public.classes drop constraint classes_capacity_check;
alter table public.classes add constraint classes_capacity_check check (capacity between 0 and 50);

-- For member requests, zero capacity means no space.
create or replace function public.has_capacity(p_class_id uuid, p_booking_type text, p_session_date date)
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
  if v_capacity = 0 then
    return false;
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

create or replace function public.request_booking(p_class_id uuid, p_booking_type text, p_session_date date default null)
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
  if v_class.capacity = 0 then
    raise exception 'Member booking is closed for this class; your instructor can add you directly.';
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
    if v_class.class_date is not null then
      raise exception 'This class is a single session; you can book only its date.';
    end if;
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

-- Staff approval ignores capacity zero, which closes only member self-booking.
create or replace function public.decide_booking(p_booking_id uuid, p_approve boolean)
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
    if v_class.capacity > 0 and not public.has_capacity(v_class.id, 'single', v_booking.session_date) then
      raise exception 'Session full; this request cannot be approved.';
    end if;
    update public.bookings
    set status = 'approved', decided_by = v_me.id, decided_at = now()
    where id = p_booking_id;
  else
    if v_class.class_date is not null then
      raise exception 'This class is a single session; a weekly booking cannot be approved.';
    end if;
    v_start := public.next_session_date(v_class.weekday, v_class.start_time);
    if v_class.capacity > 0 and not public.has_capacity(v_class.id, 'weekly', v_start) then
      raise exception 'Session full; this request cannot be approved.';
    end if;
    update public.bookings
    set status = 'approved', start_date = v_start, decided_by = v_me.id, decided_at = now()
    where id = p_booking_id;
    update public.bookings
    set status = 'cancelled', cancelled_by = v_me.id, cancelled_at = now()
    where class_id = v_class.id and member_id = v_booking.member_id and booking_type = 'single'
      and status in ('pending', 'approved') and session_date >= v_start;
  end if;
end;
$$;

-- Staff additions ignore capacity zero.
create or replace function public.add_member_to_class(p_class_id uuid, p_member_id uuid, p_booking_type text, p_session_date date default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_member public.profiles;
  v_class public.classes;
  v_start date;
  v_id uuid;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;

  select * into v_member from public.profiles where id = p_member_id;
  if v_member.id is null or not v_member.active or v_member.role <> 'member' then
    raise exception 'Only active members can be added to a class.';
  end if;

  select * into v_class from public.classes where id = p_class_id for update;
  if v_class.id is null or not v_class.active then
    raise exception 'Class not found.';
  end if;

  if exists (
    select 1 from public.bookings
    where class_id = p_class_id and member_id = p_member_id and status = 'pending'
      and (booking_type = 'weekly' or session_date = p_session_date)
  ) then
    raise exception '% already requested this class; approve the request on the Approvals page.', v_member.full_name;
  end if;

  if p_booking_type = 'single' then
    perform public.validate_session_date(v_class, p_session_date);
    if exists (
      select 1 from public.bookings
      where class_id = p_class_id and member_id = p_member_id and status = 'approved'
        and ((booking_type = 'weekly' and start_date <= p_session_date) or session_date = p_session_date)
    ) then
      raise exception '% is already booked for this class.', v_member.full_name;
    end if;
    if v_class.capacity > 0 and not public.has_capacity(p_class_id, 'single', p_session_date) then
      raise exception 'Class is full; % could not be added.', v_member.full_name;
    end if;
    insert into public.bookings (class_id, member_id, booking_type, session_date, status, decided_by, decided_at)
    values (p_class_id, p_member_id, 'single', p_session_date, 'approved', v_me.id, now())
    returning id into v_id;

  elsif p_booking_type = 'weekly' then
    if v_class.class_date is not null then
      raise exception 'This class is a single session; a weekly booking cannot be made.';
    end if;
    if exists (
      select 1 from public.bookings
      where class_id = p_class_id and member_id = p_member_id and booking_type = 'weekly' and status = 'approved'
    ) then
      raise exception '% already has a weekly booking for this class.', v_member.full_name;
    end if;
    v_start := public.next_session_date(v_class.weekday, v_class.start_time);
    if v_class.capacity > 0 and not public.has_capacity(p_class_id, 'weekly', v_start) then
      raise exception 'Class is full; % could not be added.', v_member.full_name;
    end if;
    insert into public.bookings (class_id, member_id, booking_type, start_date, status, decided_by, decided_at)
    values (p_class_id, p_member_id, 'weekly', v_start, 'approved', v_me.id, now())
    returning id into v_id;
    update public.bookings
    set status = 'cancelled', cancelled_by = v_me.id, cancelled_at = now()
    where class_id = p_class_id and member_id = p_member_id and booking_type = 'single'
      and status in ('pending', 'approved') and session_date >= v_start;

  else
    raise exception 'Invalid booking type.';
  end if;

  return v_id;
end;
$$;

create or replace function public.undo_cannot_attend(p_booking_id uuid, p_session_date date)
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
  if v_class.capacity > 0 and public.session_occupancy(v_class.id, p_session_date) >= v_class.capacity then
    raise exception 'The class filled up; this cannot be undone.';
  end if;
  delete from public.booking_exceptions where booking_id = p_booking_id and session_date = p_session_date;
end;
$$;

-- ============================================================
-- 3) CLASS DETAILS (visible to members)
-- ============================================================
alter table public.classes add column details text check (char_length(details) <= 2000);
grant insert (details), update (details) on public.classes to authenticated;

-- Details overridden for one date of a weekly class.
create table public.session_details (
  class_id uuid not null references public.classes (id) on delete cascade,
  session_date date not null,
  details text not null check (char_length(details) between 1 and 2000),
  updated_by uuid references public.profiles (id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (class_id, session_date)
);
alter table public.session_details enable row level security;
revoke all on public.session_details from anon, authenticated;
grant select on public.session_details to authenticated;
create policy session_details_read on public.session_details for select to authenticated using (true);

-- Validate that a date matches the class, including past dates.
create function public.is_class_date_valid(p_class public.classes, p_session_date date)
returns boolean
language sql
stable
set search_path = ''
as $$
  select p_session_date is not null
     and extract(isodow from p_session_date)::int = p_class.weekday
     and (p_class.class_date is null or p_class.class_date = p_session_date);
$$;

-- Staff save details for one date; empty text restores defaults.
create function public.save_session_details(p_class_id uuid, p_session_date date, p_details text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_class public.classes;
  v_body text := nullif(trim(coalesce(p_details, '')), '');
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;
  select * into v_class from public.classes where id = p_class_id;
  if v_class.id is null or not public.is_class_date_valid(v_class, p_session_date) then
    raise exception 'This class does not run on that date.';
  end if;
  if v_body is null then
    delete from public.session_details where class_id = p_class_id and session_date = p_session_date;
  else
    insert into public.session_details (class_id, session_date, details, updated_by)
    values (p_class_id, p_session_date, left(v_body, 2000), v_me.id)
    on conflict (class_id, session_date) do update
      set details = excluded.details, updated_by = excluded.updated_by, updated_at = now();
  end if;
end;
$$;

-- ============================================================
-- 4) INSTRUCTOR NOTES AND COMPLETED CLASSES
-- ============================================================
create table public.session_notes (
  class_id uuid not null references public.classes (id) on delete cascade,
  session_date date not null,
  note text not null check (char_length(note) between 1 and 4000),
  written_by uuid references public.profiles (id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (class_id, session_date)
);
alter table public.session_notes enable row level security;
revoke all on public.session_notes from anon, authenticated;
grant select on public.session_notes to authenticated;
create policy session_notes_read on public.session_notes for select to authenticated
  using ((select public.is_instructor_or_admin()));

-- Empty text deletes the note.
create function public.save_instructor_note(p_class_id uuid, p_session_date date, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_class public.classes;
  v_body text := nullif(trim(coalesce(p_note, '')), '');
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;
  select * into v_class from public.classes where id = p_class_id;
  if v_class.id is null or not public.is_class_date_valid(v_class, p_session_date) then
    raise exception 'This class does not run on that date.';
  end if;
  if v_body is null then
    delete from public.session_notes where class_id = p_class_id and session_date = p_session_date;
  else
    insert into public.session_notes (class_id, session_date, note, written_by)
    values (p_class_id, p_session_date, left(v_body, 4000), v_me.id)
    on conflict (class_id, session_date) do update
      set note = excluded.note, written_by = excluded.written_by, updated_at = now();
  end if;
end;
$$;

-- Completed classes (range at most 92 days): bookings, attendance, details, and instructor note.
create function public.completed_classes(p_start_date date, p_end_date date)
returns table (
  class_id uuid, session_date date, class_name text, instructor_name text, start_time time, end_time time, one_off boolean,
  details text, booked_count int, attended_count int, note text, note_author text, note_updated_at timestamptz)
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
  if p_end_date < p_start_date or p_end_date - p_start_date > 92 then
    raise exception 'Invalid session date range (maximum three months).';
  end if;

  return query
  select d.id, g.t::date, d.name, h.full_name, d.start_time, d.end_time, d.class_date is not null,
         coalesce(od.details, d.details),
         public.session_occupancy(d.id, g.t::date),
         (select count(*)::int from public.attendance y where y.class_id = d.id and y.session_date = g.t::date),
         n.note, y2.full_name, n.updated_at
  from generate_series(p_start_date::timestamp, p_end_date::timestamp, interval '1 day') g(t)
  join public.classes d
    on d.weekday = extract(isodow from g.t)::int and (d.class_date is null or d.class_date = g.t::date)
  join public.profiles h on h.id = d.instructor_id
  left join public.session_details od on od.class_id = d.id and od.session_date = g.t::date
  left join public.session_notes n on n.class_id = d.id and n.session_date = g.t::date
  left join public.profiles y2 on y2.id = n.written_by
  where public.session_starts_at(g.t::date, d.end_time) <= now()
    and (d.active
         or n.class_id is not null
         or exists (select 1 from public.attendance y where y.class_id = d.id and y.session_date = g.t::date))
  order by g.t desc, d.start_time desc;
end;
$$;

-- ============================================================
-- 5) CANCELLATION REQUESTS (note and staff approval)
-- ============================================================
create table public.cancellation_requests (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.bookings (id) on delete cascade,
  member_id uuid not null references public.profiles (id) on delete cascade,
  class_id uuid not null references public.classes (id) on delete cascade,
  session_date date not null,
  note text not null check (char_length(note) between 3 and 500),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'withdrawn')),
  deadline_passed boolean not null default false,   -- submitted after cancellation deadline (for example, 20:00 the day before)
  class_started boolean not null default false,   -- submitted after class started (excuse)
  created_at timestamptz not null default now(),
  decided_by uuid references public.profiles (id) on delete set null,
  decided_at timestamptz,
  decision_note text check (char_length(decision_note) <= 300)
);
create unique index cancellation_requests_pending_uk on public.cancellation_requests (booking_id, session_date) where status = 'pending';
create index cancellation_requests_status_idx on public.cancellation_requests (status, created_at);
create index cancellation_requests_member_idx on public.cancellation_requests (member_id, class_id, session_date);

alter table public.cancellation_requests enable row level security;
revoke all on public.cancellation_requests from anon, authenticated;
grant select on public.cancellation_requests to authenticated;
create policy cancellation_requests_read on public.cancellation_requests for select to authenticated
  using (member_id = (select auth.uid()) or (select public.is_instructor_or_admin()));

-- Members request cancellation or an excuse before class or within 30 days after.
create function public.submit_cancellation_request(p_class_id uuid, p_session_date date, p_note text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_class public.classes;
  v_booking public.bookings;
  v_note text := trim(coalesce(p_note, ''));
  v_today date := (now() at time zone 'Europe/Istanbul')::date;
  v_start timestamptz;
  v_id uuid;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'member' then
    raise exception 'Only members can submit cancellation requests.';
  end if;
  if char_length(v_note) < 3 then
    raise exception 'Write a short note (at least 3 characters).';
  end if;
  if char_length(v_note) > 500 then
    raise exception 'The note can be at most 500 characters.';
  end if;

  select * into v_class from public.classes where id = p_class_id;
  if v_class.id is null or not public.is_class_date_valid(v_class, p_session_date) then
    raise exception 'This class does not run on that date.';
  end if;
  if p_session_date < v_today - 30 then
    raise exception 'You can request an excuse for classes within the past 30 days.';
  end if;
  if p_session_date > v_today + 62 then
    raise exception 'Requests can be submitted at most two months ahead.';
  end if;
  v_start := public.session_starts_at(p_session_date, v_class.start_time);

  -- Approved booking covering the date, including a weekly booking the member left after class.
  select k.* into v_booking from public.bookings k
  where k.class_id = p_class_id and k.member_id = v_me.id
    and ((k.booking_type = 'single' and k.session_date = p_session_date) or (k.booking_type = 'weekly' and k.start_date <= p_session_date))
    and (k.status = 'approved'
         or (k.status = 'cancelled' and k.decided_at is not null and k.cancelled_by = k.member_id and k.cancelled_at >= v_start))
  order by (k.booking_type = 'single') desc
  limit 1;
  if v_booking.id is null then
    raise exception 'You have no approved booking for this class.';
  end if;

  if exists (select 1 from public.booking_exceptions i where i.booking_id = v_booking.id and i.session_date = p_session_date) then
    raise exception 'You have already reported that you cannot attend this class.';
  end if;
  if exists (select 1 from public.attendance y where y.class_id = p_class_id and y.session_date = p_session_date and y.member_id = v_me.id) then
    raise exception 'You have already checked in for this class; a cancellation request cannot be submitted.';
  end if;
  if exists (select 1 from public.cancellation_requests t where t.booking_id = v_booking.id and t.session_date = p_session_date and t.status = 'pending') then
    raise exception 'You already have a pending request for this class.';
  end if;

  insert into public.cancellation_requests (booking_id, member_id, class_id, session_date, note, deadline_passed, class_started)
  values (v_booking.id, v_me.id, p_class_id, p_session_date, v_note, now() > public.cancellation_deadline_at(p_session_date), now() >= v_start)
  returning id into v_id;
  return v_id;
end;
$$;

create function public.withdraw_cancellation_request(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
begin
  v_me := public.caller_profile();
  update public.cancellation_requests set status = 'withdrawn'
  where id = p_request_id and member_id = v_me.id and status = 'pending';
  if not found then
    raise exception 'Pending request not found.';
  end if;
end;
$$;

-- Staff decide. Approval cancels a single booking or marks one week of a weekly booking absent;
-- any no-show penalty for that class is excused.
create function public.decide_cancellation_request(p_request_id uuid, p_approve boolean, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_request public.cancellation_requests;
  v_booking public.bookings;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;
  select * into v_request from public.cancellation_requests where id = p_request_id for update;
  if v_request.id is null then
    raise exception 'Request not found.';
  end if;
  if v_request.status <> 'pending' then
    raise exception 'This request has already been decided.';
  end if;

  -- Silence separate booking and penalty trigger notifications during approval;
  -- the member receives only the cancellation approval notice.
  perform set_config('flexpass.silent', '1', true);

  if p_approve then
    select * into v_booking from public.bookings where id = v_request.booking_id for update;
    if v_booking.booking_type = 'single' and v_booking.status = 'approved' then
      update public.bookings
      set status = 'cancelled', cancelled_by = v_me.id, cancelled_at = now()
      where id = v_booking.id;
    elsif v_booking.booking_type = 'weekly' then
      insert into public.booking_exceptions (booking_id, session_date) values (v_booking.id, v_request.session_date)
      on conflict do nothing;
    end if;
    update public.penalties
    set status = 'excused', excuse_note = left('Cancellation request approved: ' || v_request.note, 200), decided_by = v_me.id
    where class_id = v_request.class_id and session_date = v_request.session_date and member_id = v_request.member_id and status = 'active';
  end if;

  perform set_config('flexpass.silent', '', true);

  update public.cancellation_requests
  set status = case when p_approve then 'approved' else 'rejected' end,
      decided_by = v_me.id,
      decided_at = now(),
      decision_note = nullif(left(trim(coalesce(p_note, '')), 300), '')
  where id = p_request_id;
end;
$$;

-- Request notifications go to staff; decisions go to the member.
create function public.cancellation_request_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_member text;
  v_class text;
  v_what text;
begin
  select full_name into v_member from public.profiles where id = new.member_id;
  select name into v_class from public.classes where id = new.class_id;
  v_what := v_class || ' · ' || public.format_date_long(new.session_date);

  if tg_op = 'INSERT' then
    perform public.send_notification(public.staff_recipients(true), 'cancellation_request',
      case when new.class_started then 'Excuse notice'
           when new.deadline_passed then '⏰ Late cancellation request'
           else 'Cancellation request' end,
      v_member || ', ' || v_what || ': “' || left(new.note, 140) || '”',
      '/management/approvals.html', new.booking_id);
  elsif old.status = 'pending' and new.status in ('approved', 'rejected') then
    perform public.send_notification(array[new.member_id],
      case when new.status = 'approved' then 'cancellation_approved' else 'cancellation_rejected' end,
      case when new.status = 'approved' then 'Your cancellation request was approved' else 'Your cancellation request was rejected' end,
      v_what || case when new.status = 'approved'
                   then ' request was approved; you are not expected to attend this class.'
                   else ' request was rejected; your booking remains active.' end
        || coalesce(' Not: ' || new.decision_note, ''),
      '/my-booking-status.html', new.booking_id);
  end if;
  return new;
end;
$$;

create trigger cancellation_requests_notification
  after insert or update of status on public.cancellation_requests
  for each row execute function public.cancellation_request_notification();

-- Existing notification triggers are silenced during approval.
drop trigger bookings_notification on public.bookings;
create trigger bookings_notification
  after insert or update of status on public.bookings
  for each row when (coalesce(current_setting('flexpass.silent', true), '') <> '1')
  execute function public.booking_notification();

drop trigger booking_exceptions_notification on public.booking_exceptions;
create trigger booking_exceptions_notification
  after insert or delete on public.booking_exceptions
  for each row when (coalesce(current_setting('flexpass.silent', true), '') <> '1')
  execute function public.exception_notification();

drop trigger penalties_notification on public.penalties;
create trigger penalties_notification
  after insert or update of status on public.penalties
  for each row when (coalesce(current_setting('flexpass.silent', true), '') <> '1')
  execute function public.penalty_notification();

-- Members can no longer directly cancel an approved single booking; they submit a request.
-- Pending requests can still be withdrawn, and weekly bookings can still be left directly.
create or replace function public.cancel_booking(p_booking_id uuid)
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

  if v_booking.status = 'approved' and v_booking.booking_type = 'single' and not v_authorized then
    raise exception 'To cancel an approved booking, submit a cancellation request with a short note.';
  end if;

  update public.bookings
  set status = 'cancelled', cancelled_by = v_me.id, cancelled_at = now()
  where id = p_booking_id;

  -- The booking closed, so pending cancellation requests for it are no longer needed.
  update public.cancellation_requests set status = 'withdrawn'
  where booking_id = p_booking_id and status = 'pending';

  return v_booking.status = 'approved' and v_booking.member_id = v_me.id;
end;
$$;

-- Cannot-attend notices now use a cancellation request with a note and approval.
create or replace function public.cannot_attend_this_week(p_booking_id uuid, p_session_date date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'Report the class you cannot attend with a short note; your instructor will review it.';
end;
$$;

-- ============================================================
-- 6) SESSION LIST AND ATTENDANCE HISTORY: add details and cancellation request status.
-- ============================================================
drop function public.session_list(date, date);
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
  cannot_attend boolean,
  one_off boolean,
  details text,
  custom_details boolean,
  cancellation_request_status text,
  cancellation_request_id uuid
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
    (k.id is not null and exists (select 1 from public.booking_exceptions i where i.booking_id = k.id and i.session_date = g.t::date)),
    d.class_date is not null,
    coalesce(od.details, d.details),
    od.class_id is not null,
    t.status,
    t.id
  from generate_series(p_start_date::timestamp, p_end_date::timestamp, interval '1 day') g(t)
  join public.classes d
    on d.active and d.weekday = extract(isodow from g.t)::int and (d.class_date is null or d.class_date = g.t::date)
  join public.profiles h on h.id = d.instructor_id
  left join public.session_details od on od.class_id = d.id and od.session_date = g.t::date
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
  left join lateral (
    select t2.status, t2.id from public.cancellation_requests t2
    where t2.member_id = v_me.id and t2.class_id = d.id and t2.session_date = g.t::date and t2.status <> 'withdrawn'
    order by t2.created_at desc
    limit 1
  ) t on true
  order by g.t, d.start_time;
end;
$$;

drop function public.my_attendance();
create function public.my_attendance()
returns table (
  session_date date, class_name text, start_time time, status text,
  penalty_id uuid, points smallint, penalty_status text, excuse_note text, scanned_at timestamptz,
  class_id uuid, request_status text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
begin
  v_me := public.caller_profile();
  perform public.process_no_shows();

  return query
  select x.*,
    (select t.status from public.cancellation_requests t
     where t.member_id = v_me.id and t.class_id = x.class_id and t.session_date = x.session_date and t.status <> 'withdrawn'
     order by t.created_at desc limit 1)
  from (
    select y.session_date, d.name, d.start_time, y.status, c.id, c.points, c.status, c.excuse_note, y.scanned_at, d.id
    from public.attendance y
    join public.classes d on d.id = y.class_id
    left join public.penalties c
      on c.class_id = y.class_id and c.session_date = y.session_date and c.member_id = y.member_id and c.penalty_type = 'late'
    where y.member_id = v_me.id
    union all
    select c.session_date, d.name, d.start_time, 'no_show', c.id, c.points, c.status, c.excuse_note, null::timestamptz, d.id
    from public.penalties c
    join public.classes d on d.id = c.class_id
    where c.member_id = v_me.id and c.penalty_type = 'no_show'
      and not exists (select 1 from public.attendance y where y.class_id = c.class_id and y.session_date = c.session_date and y.member_id = c.member_id)
  ) x(session_date, name, start_time, status, penalty_id, points, penalty_status, excuse_note, scanned_at, class_id)
  order by 1 desc, 3 desc
  limit 120;
end;
$$;

-- ============================================================
-- 7) FUNCTION PERMISSIONS
-- ============================================================
revoke all on function
  public.is_class_date_valid(public.classes, date),
  public.save_session_details(uuid, date, text),
  public.save_instructor_note(uuid, date, text),
  public.completed_classes(date, date),
  public.submit_cancellation_request(uuid, date, text),
  public.withdraw_cancellation_request(uuid),
  public.decide_cancellation_request(uuid, boolean, text),
  public.cancellation_request_notification(),
  public.session_list(date, date),
  public.my_attendance()
from public, anon, authenticated;

grant execute on function
  public.save_session_details(uuid, date, text),
  public.save_instructor_note(uuid, date, text),
  public.completed_classes(date, date),
  public.submit_cancellation_request(uuid, date, text),
  public.withdraw_cancellation_request(uuid),
  public.decide_cancellation_request(uuid, boolean, text),
  public.session_list(date, date),
  public.my_attendance()
to authenticated;
