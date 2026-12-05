-- Facility branding and administrator-managed class types.
alter table public.settings
  add column facility_name text not null default 'FlexPass' check (char_length(trim(facility_name)) between 1 and 100),
  add column facility_type text not null default 'studio' check (facility_type in ('studio', 'campus_club'));
grant update (facility_name, facility_type) on public.settings to authenticated;
-- The sign-in page can read branding without revealing other settings.
grant select (facility_name, facility_type) on public.settings to anon;
create policy settings_public_brand on public.settings for select to anon using (true);

create table public.class_types (
  id uuid primary key default gen_random_uuid(),
  name text not null unique check (char_length(trim(name)) between 2 and 80),
  emoji text not null default '◆' check (char_length(emoji) between 1 and 16),
  color text not null default '#13254a' check (color ~ '^#[0-9A-Fa-f]{6}$'),
  active boolean not null default true,
  sort integer not null default 100
);
alter table public.class_types enable row level security;
revoke all on public.class_types from anon, authenticated;
grant select, insert, update on public.class_types to authenticated;
create policy class_types_read on public.class_types for select to authenticated using (true);
create policy class_types_insert on public.class_types for insert to authenticated with check ((select public.is_admin()));
create policy class_types_update on public.class_types for update to authenticated
  using ((select public.is_admin())) with check ((select public.is_admin()));
insert into public.class_types (name, emoji, color, sort) values
  ('Pilates Mat', '🧘', '#8A5A44', 10),
  ('Reformer', '💪', '#7C5FA3', 20),
  ('Yoga', '🧘', '#547D67', 30),
  ('HIIT', '⚡', '#D76543', 40),
  ('Dance', '💃', '#B55288', 50),
  ('Open Gym', '🏋️', '#3D7294', 60),
  ('Club Meeting', '◆', '#13254a', 70);

-- The old trigger limited names to four rowing-team labels.
drop trigger if exists classes_name_check on public.classes;
drop function if exists public.check_class_name();

-- Keep penalty codes because historical penalties and functions reference them.
update public.penalty_types set name = case code
  when 'last_minute' then 'Last-minute arrival'
  when 'late' then 'Late arrival'
  when 'no_show' then 'No-show'
  when 'cancellation' then 'Session cancellation'
  when 'late_cancellation' then 'Late cancellation'
  when 'low_weekly_attendance' then 'Low weekly attendance'
  when 'missed_event' then 'Unexcused absence from event'
  when 'equipment_damage' then 'Equipment damage'
  when 'safety_violation' then 'Safety rule violation'
  when 'concealed_injury' then 'Concealing an injury'
end,
sanction = null
where code in ('last_minute','late','no_show','cancellation','late_cancellation','low_weekly_attendance','missed_event','equipment_damage','safety_violation','concealed_injury');

-- Recreated from the latest pre-FlexPass definitions; only user-facing literals change.
create or replace function public.caller_profile()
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

create or replace function public.validate_session_date(p_class public.classes, p_session_date date)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if p_session_date is null or extract(isodow from p_session_date)::int <> p_class.weekday
     or (p_class.class_date is not null and p_session_date <> p_class.class_date) then
    raise exception 'There is no class on this date.';
  end if;
  if public.session_starts_at(p_session_date, p_class.start_time) <= now() then
    raise exception 'This class has already started.';
  end if;
  if p_session_date > (now() at time zone 'Europe/Istanbul')::date + 62 then
    raise exception 'You can book up to two months ahead.';
  end if;
end;
$$;

create or replace function public.cannot_attend_this_week(p_booking_id uuid, p_session_date date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'Use the cancellation request with a short note; your instructor will review it.';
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
    raise exception 'The class is now full, so this cannot be restored.';
  end if;
  delete from public.booking_exceptions where booking_id = p_booking_id and session_date = p_session_date;
end;
$$;

create or replace function public.delete_class(p_class_id uuid)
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

create or replace function public.session_list(p_start_date date, p_end_date date)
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
    raise exception 'Invalid date range.';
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

create or replace function public.session_participants(p_class_id uuid, p_session_date date)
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

create or replace function public.check_class_instructor()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.profiles where id = new.instructor_id and role = 'instructor' and active
  ) then
    raise exception 'The selected person is not an active instructor.';
  end if;
  return new;
end;
$$;

create or replace function public.set_class_date()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.class_date is not null then
    if (tg_op = 'INSERT' or new.class_date is distinct from old.class_date)
       and new.class_date < (now() at time zone 'Europe/Istanbul')::date then
      raise exception 'A one-time class cannot be scheduled in the past.';
    end if;
    new.weekday := extract(isodow from new.class_date)::smallint;
  end if;
  return new;
end;
$$;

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
    raise exception '% has already requested this class; approve the request on the Approvals page.', v_member.full_name;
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
      raise exception 'This is a one-time class; a weekly booking is not available.';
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

create or replace function public.format_date_long(p_date date)
returns text
language sql
immutable
set search_path = ''
as $$
  select extract(day from p_date)::int || ' ' ||
    (array['January','February','March','April','May','June','July','August','September','October','November','December'])[extract(month from p_date)::int]
    || ' ' ||
    (array['Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday'])[extract(isodow from p_date)::int];
$$;

create or replace function public.booking_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_member public.profiles;
  v_class public.classes;
  v_what text;
  v_who text;
  v_member_self boolean;
  PAGE_APPROVALS constant text := '/management/approvals.html';
  PAGE_MY_BOOKING_STATUS constant text := '/my-booking-status.html';
  PAGE_CLASS_MANAGEMENT constant text := '/management/classes.html';
begin
  if tg_op = 'UPDATE' and new.status = old.status then
    return new;
  end if;

  select * into v_member from public.profiles where id = new.member_id;
  select * into v_class from public.classes where id = new.class_id;
  v_what := v_class.name || ' · ' || case when new.booking_type = 'single' then public.format_date_long(new.session_date) else 'every week' end;
  v_who := v_member.full_name;
  v_member_self := auth.uid() = new.member_id;

  if tg_op = 'INSERT' then
    if new.status = 'pending' then
      perform public.send_notification(public.staff_recipients(true), 'booking_request',
        'New booking request', v_who || ', ' || v_what || ' booking requested.', PAGE_APPROVALS, new.id);
    elsif new.status = 'approved' then
      perform public.send_notification(array[new.member_id], 'added',
        'You were added to a class', v_what || ' class booking was added.', PAGE_MY_BOOKING_STATUS, new.id);
    end if;
    return new;
  end if;

  -- UPDATE: status changed.
  if old.status = 'pending' and new.status = 'approved' then
    perform public.send_notification(array[new.member_id], 'approved',
      'Your request was approved', v_what || ' booking was approved.', PAGE_MY_BOOKING_STATUS, new.id);

  elsif old.status = 'pending' and new.status = 'rejected' then
    perform public.send_notification(array[new.member_id], 'rejected',
      'Your request was rejected', v_what || ' request was rejected.', PAGE_MY_BOOKING_STATUS, new.id);

  elsif new.status = 'cancelled' then
    if v_member_self then
      if old.status = 'approved' then
        perform public.send_notification(public.staff_recipients(true), 'booking_cancelled',
          'Booking cancelled',
          v_who || ', ' || v_what || case when new.booking_type = 'weekly' then ' left the booking.' else ' cancelled the booking.' end,
          PAGE_CLASS_MANAGEMENT, new.id);
      else
        perform public.send_notification(public.staff_recipients(false), 'request_withdrawn',
          'Request withdrawn', v_who || ', ' || v_what || ' withdrew the request.', PAGE_APPROVALS, new.id);
      end if;
    elsif v_member.active and v_member.role = 'member' and not (
      -- Do not send a separate notice for single bookings superseded by weekly approval.
      new.booking_type = 'single' and exists (
        select 1 from public.bookings k
        where k.class_id = new.class_id and k.member_id = new.member_id and k.booking_type = 'weekly' and k.status = 'approved')
    ) then
      if not v_class.active then
        perform public.send_notification(array[new.member_id], 'cancelled',
          'Your booking was cancelled', v_what || ' was removed, so your booking was cancelled.', PAGE_MY_BOOKING_STATUS, new.id);
      elsif old.status = 'approved' then
        perform public.send_notification(array[new.member_id], 'removed',
          'You were removed from a class', v_what || ' class booking was removed.', PAGE_MY_BOOKING_STATUS, new.id);
      else
        perform public.send_notification(array[new.member_id], 'cancelled',
          'Your request was cancelled', v_what || ' request was cancelled.', PAGE_MY_BOOKING_STATUS, new.id);
      end if;
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.exception_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_booking public.bookings;
  v_member public.profiles;
  v_class public.classes;
  v_row public.booking_exceptions;
begin
  if tg_op = 'DELETE' then
    v_row := old;
  else
    v_row := new;
  end if;
  select * into v_booking from public.bookings where id = v_row.booking_id;
  if v_booking.id is null then
    return null;
  end if;
  select * into v_member from public.profiles where id = v_booking.member_id;
  select * into v_class from public.classes where id = v_booking.class_id;

  if tg_op = 'INSERT' then
    perform public.send_notification(public.staff_recipients(true), 'cannot_attend',
      'Not attending this week',
      v_member.full_name || ', ' || v_class.name || ' · ' || public.format_date_long(v_row.session_date) || ' reported they cannot attend.',
      '/management/classes.html', v_booking.id);
  else
    perform public.send_notification(public.staff_recipients(false), 'cannot_attend_undone',
      'Attending again',
      v_member.full_name || ', ' || v_class.name || ' · ' || public.format_date_long(v_row.session_date) || ' withdrew their absence notice.',
      '/management/classes.html', v_booking.id);
  end if;
  return null;
end;
$$;

create or replace function public.password_request_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.send_notification(public.staff_recipients(false), 'password_request',
    'Password reset request', '@' || new.entered_username || ' requested a password reset.',
    '/admin/requests.html', null);
  return new;
end;
$$;

create or replace function public.session_roster(p_start_date date, p_end_date date)
returns table (class_id uuid, session_date date, member_id uuid, full_name text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform public.caller_profile();
  if p_end_date < p_start_date or p_end_date - p_start_date > 62 then
    raise exception 'Invalid date range.';
  end if;

  return query
  select d.id, g.t::date, p.id, p.full_name
  from generate_series(p_start_date::timestamp, p_end_date::timestamp, interval '1 day') g(t)
  join public.classes d
    on d.active and d.weekday = extract(isodow from g.t)::int and (d.class_date is null or d.class_date = g.t::date)
  join public.bookings k
    on k.class_id = d.id and k.status = 'approved'
   and ((k.booking_type = 'single' and k.session_date = g.t::date) or (k.booking_type = 'weekly' and k.start_date <= g.t::date))
  join public.profiles p on p.id = k.member_id and p.active
  where not exists (
    select 1 from public.booking_exceptions i where i.booking_id = k.id and i.session_date = g.t::date)
  order by g.t, d.start_time, p.full_name;
end;
$$;

create or replace function public.penalty_summary()
returns table (member_id uuid, full_name text, total int, penalty_count int, excused_count int, appeal_count int)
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
  perform public.process_no_shows();

  return query
  select p.id, p.full_name,
         coalesce(sum(c.points) filter (where c.status = 'active'), 0)::int,
         (count(c.id) filter (where c.status = 'active'))::int,
         (count(c.id) filter (where c.status = 'excused'))::int,
         (select count(*)::int from public.penalty_appeals i where i.member_id = p.id and i.status = 'pending')
  from public.profiles p
  left join public.penalties c on c.member_id = p.id
  where p.active and p.role = 'member'
  group by p.id, p.full_name
  order by 3 desc, p.full_name;
end;
$$;

create or replace function public.set_penalty_status(p_penalty_id uuid, p_active boolean, p_note text default null)
returns void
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
  update public.penalties
  set status = case when p_active then 'active' else 'excused' end,
      excuse_note = case when p_active then null else nullif(left(trim(coalesce(p_note, '')), 200), '') end,
      decided_by = v_me.id
  where id = p_penalty_id;
  if not found then
    raise exception 'Penalty not found.';
  end if;
end;
$$;

create or replace function public.save_attendance_settings(p_opens_min_before int, p_on_time_min_before int, p_closes_min_after int)
returns void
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
  if p_opens_min_before not between 0 and 180 then raise exception 'Check-in opening time must be 0–180 minutes.'; end if;
  if p_on_time_min_before not between 0 and 60 then raise exception 'Early arrival time must be 0–60 minutes.'; end if;
  if p_on_time_min_before > p_opens_min_before then raise exception 'Early arrival time cannot exceed the check-in opening time.'; end if;
  if p_closes_min_after not between 0 and 120 then raise exception 'Check-in closing time must be 0–120 minutes.'; end if;
  update public.settings
  set checkin_opens_min_before = p_opens_min_before, on_time_min_before = p_on_time_min_before, checkin_closes_min_after = p_closes_min_after;
end;
$$;

create or replace function public.get_qr_code()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_code text;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'admin' then
    raise exception 'Administrator access is required.';
  end if;
  select code into v_code from public.qr_settings;
  return v_code;
end;
$$;

create or replace function public.regenerate_qr_code()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_code text;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'admin' then
    raise exception 'Administrator access is required.';
  end if;
  v_code := public.generate_code();
  update public.qr_settings set code = v_code, changed_at = now();
  return v_code;
end;
$$;

create or replace function public.penalty_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_class text;
  v_name text;
  v_what text;
begin
  select name into v_class from public.classes where id = new.class_id;
  select name into v_name from public.penalty_types where code = new.penalty_type;
  v_what := coalesce(v_class || ' · ', '') || public.format_date_long(new.session_date);
  if tg_op = 'INSERT' then
    perform public.send_notification(array[new.member_id], 'penalty', 'Penalty points',
      v_what || ': ' || v_name || ' — ' || new.points || ' penalty points added.'
        || coalesce(' Consequence: ' || new.sanction || '.', '')
        || coalesce(' Note: ' || new.note_text, ''),
      '/my-penalty-points.html', null);
  elsif old.status = 'active' and new.status = 'excused' then
    perform public.send_notification(array[new.member_id], 'penalty_excused', 'Your penalty was removed',
      v_what || ': ' || v_name || ' — ' || new.points || ' penalty points removed.',
      '/my-penalty-points.html', null);
  end if;
  return new;
end;
$$;

create or replace function public.save_session_details(p_class_id uuid, p_session_date date, p_details text)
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
    raise exception 'There is no class on this date.';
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

create or replace function public.save_instructor_note(p_class_id uuid, p_session_date date, p_note text)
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
    raise exception 'There is no class on this date.';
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

create or replace function public.completed_classes(p_start_date date, p_end_date date)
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
    raise exception 'Invalid date range (maximum three months).';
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

create or replace function public.submit_cancellation_request(p_class_id uuid, p_session_date date, p_note text)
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
    raise exception 'Only members can request cancellation.';
  end if;
  if char_length(v_note) < 3 then
    raise exception 'Enter a short explanation (at least three characters).';
  end if;
  if char_length(v_note) > 500 then
    raise exception 'The explanation can be at most 500 characters.';
  end if;

  select * into v_class from public.classes where id = p_class_id;
  if v_class.id is null or not public.is_class_date_valid(v_class, p_session_date) then
    raise exception 'There is no class on this date.';
  end if;
  if p_session_date > v_today + 62 then
    raise exception 'You can send a request for classes up to two months ahead.';
  end if;
  v_start := public.session_starts_at(p_session_date, v_class.start_time);
  if now() >= v_start then
    raise exception 'Cancellation requests close when the class starts. If you received penalty points, you can appeal on My penalty points.';
  end if;

  select k.* into v_booking from public.bookings k
  where k.class_id = p_class_id and k.member_id = v_me.id
    and ((k.booking_type = 'single' and k.session_date = p_session_date) or (k.booking_type = 'weekly' and k.start_date <= p_session_date))
    and k.status = 'approved'
  order by (k.booking_type = 'single') desc
  limit 1;
  if v_booking.id is null then
    raise exception 'You do not have an approved booking for this class.';
  end if;

  if exists (select 1 from public.booking_exceptions i where i.booking_id = v_booking.id and i.session_date = p_session_date) then
    raise exception 'Your absence is already recorded for this class.';
  end if;
  if exists (select 1 from public.attendance y where y.class_id = p_class_id and y.session_date = p_session_date and y.member_id = v_me.id) then
    raise exception 'You have checked in, so you cannot request cancellation.';
  end if;
  if exists (select 1 from public.cancellation_requests t where t.booking_id = v_booking.id and t.session_date = p_session_date and t.status = 'pending') then
    raise exception 'You already have a pending request for this class.';
  end if;

  insert into public.cancellation_requests (booking_id, member_id, class_id, session_date, note, deadline_passed, class_started)
  values (v_booking.id, v_me.id, p_class_id, p_session_date, v_note, now() > public.cancellation_deadline_at(p_session_date), false)
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.withdraw_cancellation_request(p_request_id uuid)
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

create or replace function public.cancellation_request_notification()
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
      case when new.class_started then 'Absence notice'
           when new.deadline_passed then '⏰ Late cancellation request'
           else 'Cancellation request' end,
      v_member || ', ' || v_what || ': “' || left(new.note, 140) || '”',
      '/management/approvals.html', new.booking_id);
  elsif old.status = 'pending' and new.status in ('approved', 'rejected') then
    perform public.send_notification(array[new.member_id],
      case when new.status = 'approved' then 'cancellation_approved' else 'cancellation_rejected' end,
      case when new.status = 'approved' then 'Your cancellation request was approved' else 'Your cancellation request was rejected' end,
      v_what || case when new.status = 'approved'
                   then ' request was approved; you are not expected to attend.'
                        || case when new.penalty_points > 0 then ' Cancellation penalty: ' || new.penalty_points || ' penalty points.' else '' end
                   else ' request was rejected; your booking remains active.' end
        || coalesce(' Note: ' || new.decision_note, ''),
      '/my-booking-status.html', new.booking_id);
  end if;
  return new;
end;
$$;

create or replace function public.add_penalties(p_member_ids uuid[], p_penalty_type text, p_session_date date, p_note text default null)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_type public.penalty_types;
  v_ids uuid[];
  v_today date := (now() at time zone 'Europe/Istanbul')::date;
  v_note text := nullif(trim(coalesce(p_note, '')), '');
  n int;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;
  select array_agg(distinct x) into v_ids from unnest(coalesce(p_member_ids, '{}')) x;
  if v_ids is null or cardinality(v_ids) = 0 then
    raise exception 'Select at least one member.';
  end if;
  if cardinality(v_ids) > 50 then
    raise exception 'You can add a penalty to at most 50 members at once.';
  end if;
  select * into v_type from public.penalty_types where code = p_penalty_type and not automatic and active;
  if v_type.code is null then
    raise exception 'Invalid penalty type.';
  end if;
  if v_type.points < 1 then
    raise exception 'This penalty type has zero points; set its points in Settings first.';
  end if;
  if p_session_date is null or p_session_date > v_today or p_session_date < v_today - 90 then
    raise exception 'Choose a date within the last 90 days, no later than today.';
  end if;
  if char_length(coalesce(v_note, '')) > 200 then
    raise exception 'Note can be at most 200 characters.';
  end if;

  insert into public.penalties (member_id, session_date, penalty_type, points, sanction, note_text, added_by)
  select p.id, p_session_date, v_type.code, v_type.points, v_type.sanction, v_note, v_me.id
  from public.profiles p
  where p.id = any (v_ids) and p.active and p.role = 'member';
  get diagnostics n = row_count;
  if n <> cardinality(v_ids) then
    raise exception 'A selected member is missing or inactive; no penalties were added.';
  end if;
  return n;
end;
$$;

create or replace function public.add_penalty_type(p_name text, p_points int, p_sanction text default null)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_name text := trim(coalesce(p_name, ''));
  v_sanction text := nullif(trim(coalesce(p_sanction, '')), '');
  v_code text;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;
  if char_length(v_name) not between 2 and 80 then
    raise exception 'Penalty name must be 2–80 characters.';
  end if;
  if p_points is null or p_points not between 1 and 100 then
    raise exception 'Penalty points must be 1–100.';
  end if;
  if char_length(coalesce(v_sanction, '')) > 200 then
    raise exception 'Consequence text can be at most 200 characters.';
  end if;
  v_code := 'custom_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10);
  insert into public.penalty_types (code, name, points, sanction, automatic, sort)
  values (v_code, v_name, p_points, v_sanction, false,
          200 + (select count(*)::int from public.penalty_types where not automatic));
  return v_code;
end;
$$;

create or replace function public.update_penalty_type(p_code text, p_name text, p_points int, p_sanction text, p_active boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_type public.penalty_types;
  v_name text := trim(coalesce(p_name, ''));
  v_sanction text := nullif(trim(coalesce(p_sanction, '')), '');
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;
  select * into v_type from public.penalty_types where code = p_code for update;
  if v_type.code is null then
    raise exception 'Penalty type not found.';
  end if;
  if p_points is null or p_points not between 0 and 100 then
    raise exception 'Penalty points must be 0–100.';
  end if;
  if char_length(coalesce(v_sanction, '')) > 200 then
    raise exception 'Consequence text can be at most 200 characters.';
  end if;

  if v_type.automatic then
    update public.penalty_types set points = p_points, sanction = v_sanction where code = p_code;
  else
    if char_length(v_name) not between 2 and 80 then
      raise exception 'Penalty name must be 2–80 characters.';
    end if;
    if p_points < 1 then
      raise exception 'A manual penalty must have at least one point; deactivate it if unused.';
    end if;
    update public.penalty_types
    set name = v_name, points = p_points, sanction = v_sanction, active = coalesce(p_active, true)
    where code = p_code;
  end if;
end;
$$;

create or replace function public.submit_penalty_appeal(p_penalty_id uuid, p_note text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_penalty public.penalties;
  v_note text := trim(coalesce(p_note, ''));
  v_existing text;
  v_id uuid;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'member' then
    raise exception 'Only members can appeal.';
  end if;
  if char_length(v_note) < 3 then
    raise exception 'Enter a short reason for the appeal (at least three characters).';
  end if;
  if char_length(v_note) > 500 then
    raise exception 'The explanation can be at most 500 characters.';
  end if;
  select * into v_penalty from public.penalties where id = p_penalty_id and member_id = v_me.id;
  if v_penalty.id is null then
    raise exception 'Penalty not found.';
  end if;
  if v_penalty.status <> 'active' then
    raise exception 'This penalty was already removed; no appeal is needed.';
  end if;
  if now() > v_penalty.created_at + interval '14 days' then
    raise exception 'The 14-day appeal window has ended.';
  end if;
  select status into v_existing from public.penalty_appeals where penalty_id = p_penalty_id and status <> 'withdrawn';
  if found then
    raise exception '%', case when v_existing = 'pending' then 'Your appeal for this penalty is pending.'
                              else 'You have already appealed this penalty.' end;
  end if;

  insert into public.penalty_appeals (penalty_id, member_id, note) values (p_penalty_id, v_me.id, v_note)
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.withdraw_penalty_appeal(p_appeal_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
begin
  v_me := public.caller_profile();
  update public.penalty_appeals set status = 'withdrawn'
  where id = p_appeal_id and member_id = v_me.id and status = 'pending';
  if not found then
    raise exception 'Pending appeal not found.';
  end if;
end;
$$;

create or replace function public.decide_penalty_appeal(p_appeal_id uuid, p_approve boolean, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_appeal public.penalty_appeals;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;
  select * into v_appeal from public.penalty_appeals where id = p_appeal_id for update;
  if v_appeal.id is null then
    raise exception 'Appeal not found.';
  end if;
  if v_appeal.status <> 'pending' then
    raise exception 'This appeal has already been decided.';
  end if;

  -- Suppress the penalty removal notice; send only the appeal result to the member.
  perform set_config('flexpass.silent', '1', true);
  if p_approve then
    update public.penalties
    set status = 'excused', excuse_note = left('Appeal accepted: ' || v_appeal.note, 200), decided_by = v_me.id
    where id = v_appeal.penalty_id;
  end if;
  perform set_config('flexpass.silent', '', true);

  update public.penalty_appeals
  set status = case when p_approve then 'approved' else 'rejected' end,
      decided_by = v_me.id,
      decided_at = now(),
      decision_note = nullif(left(trim(coalesce(p_note, '')), 300), '')
  where id = p_appeal_id;
end;
$$;

create or replace function public.penalty_appeal_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_member text;
  v_penalty public.penalties;
  v_name text;
  v_class text;
  v_what text;
begin
  select * into v_penalty from public.penalties where id = new.penalty_id;
  select full_name into v_member from public.profiles where id = new.member_id;
  select name into v_name from public.penalty_types where code = v_penalty.penalty_type;
  select name into v_class from public.classes where id = v_penalty.class_id;
  v_what := v_name || ' · ' || coalesce(v_class || ' · ', '') || public.format_date_long(v_penalty.session_date) || ' (' || v_penalty.points || ' points)';

  if tg_op = 'INSERT' then
    perform public.send_notification(public.staff_recipients(true), 'penalty_appeal', 'Penalty appeal',
      v_member || ', ' || v_what || ': “' || left(new.note, 140) || '”',
      '/management/approvals.html', null);
  elsif old.status = 'pending' and new.status in ('approved', 'rejected') then
    perform public.send_notification(array[new.member_id],
      case when new.status = 'approved' then 'penalty_appeal_approved' else 'penalty_appeal_rejected' end,
      case when new.status = 'approved' then 'Your appeal was accepted' else 'Your appeal was rejected' end,
      v_what || case when new.status = 'approved' then ': your appeal was accepted and the penalty points were removed.'
                   else ': your appeal was rejected and the penalty points remain.' end
        || coalesce(' Note: ' || new.decision_note, ''),
      '/my-penalty-points.html', null);
  end if;
  return new;
end;
$$;

-- Attendance date must match the class schedule (message translated only).
create or replace function public.attendance_check()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.classes
    where id = new.class_id
      and weekday = extract(isodow from new.session_date)::int
      and (class_date is null or class_date = new.session_date)
  ) then
    raise exception 'This class does not run on that date.';
  end if;
  return new;
end;
$$;

-- The excuse note doubles as a marker, so existing rows are migrated with the function.
update public.penalties set excuse_note = 'Attendance added manually' where excuse_note = 'Attendance added manually';

create or replace function public.manual_attendance_fix_penalty()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' and new.source = 'manual' then
    update public.penalties
    set status = 'excused', excuse_note = 'Attendance added manually'
    where class_id = new.class_id and session_date = new.session_date and member_id = new.member_id
      and penalty_type = 'no_show' and status = 'active';
  elsif tg_op = 'DELETE' and old.source = 'manual' then
    update public.penalties
    set status = 'active', excuse_note = null
    where class_id = old.class_id and session_date = old.session_date and member_id = old.member_id
      and penalty_type = 'no_show' and status = 'excused' and excuse_note = 'Attendance added manually';
  end if;
  return null;
end;
$$;
