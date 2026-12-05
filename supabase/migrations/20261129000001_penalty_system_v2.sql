-- Penalty system v2
--
--  * Penalty types live in one table: automatic rules and manually added types; points and sanctions are set in Settings.
--  * Attendance bands: early (on time), last minute (1 point), late (2 points), and no-show (5 points).
--  * Cancellation approval can apply or waive a penalty; a late request costs 3 points.
--  * Leaving a weekly booking after the next class cancellation deadline costs 3 points.
--  * Staff can add penalties manually; members appeal, and staff decide appeals.
--
-- Old test penalties are deleted; no-show counting begins now and past sessions are not penalized again.

delete from public.penalties;
update public.settings set penalties_start_at = now();

-- ============================================================
-- 1) PENALTY TYPES
-- ============================================================
create table public.penalty_types (
  code text primary key check (code ~ '^[a-z0-9_]{2,30}$'),
  name text not null check (char_length(name) between 2 and 80),
  points smallint not null check (points between 0 and 100),
  sanction text check (char_length(sanction) <= 200),
  automatic boolean not null default false,     -- true: system creates these for attendance or cancellation; false: staff adds them manually
  active boolean not null default true,         -- whether a manually added type appears in the selection list
  sort int not null default 100
);
alter table public.penalty_types enable row level security;
revoke all on public.penalty_types from anon, authenticated;
grant select on public.penalty_types to authenticated;
create policy penalty_types_read on public.penalty_types for select to authenticated using (true);

insert into public.penalty_types (code, name, points, sanction, automatic, sort) values
  ('last_minute', 'Last-minute arrival before training', 1, 'Wash the boat and oars', true, 10),
  ('late', 'Late arrival to training', 2, 'May be denied entry to class', true, 20),
  ('no_show', 'Missed training', 5, null, true, 30),
  ('cancellation', 'Training cancellation', 2, null, true, 40),
  ('late_cancellation', 'Late training cancellation', 3, 'Wash the boat and oars', true, 50),
  ('low_weekly_attendance', 'Fewer than 2 training sessions in a week', 1, null, false, 100),
  ('missed_event', 'Unexcused absence from an event', 5, 'Pay costs and event registration fee', false, 110),
  ('equipment_damage', 'Equipment or boat damage', 3, 'Repair it or help with the repair', false, 120),
  ('safety_violation', 'Safety rule violation', 4, 'Leave the water; training ends for the day', false, 130),
  ('concealed_injury', 'Concealing an injury', 1, 'No training until assessed by a physiotherapist', false, 140);

create function public.get_penalty_type(p_code text)
returns public.penalty_types
language sql
stable
security definer
set search_path = ''
as $$
  select * from public.penalty_types where code = p_code;
$$;

-- ============================================================
-- 2) SETTINGS: points moved to penalty types; the on-time period now ends before class starts.
-- ============================================================
alter table public.settings drop constraint settings_late_order;
alter table public.settings
  drop column on_time_min_after,
  drop column late_points,
  drop column no_show_points,
  add column on_time_min_before smallint not null default 5 check (on_time_min_before between 0 and 60);

-- ============================================================
-- 3) PENALTIES TABLE
-- ============================================================
alter table public.penalties drop constraint penalties_penalty_type_check;
alter table public.penalties alter column class_id drop not null;   -- manually added penalties need not belong to a class
alter table public.penalties
  add column sanction text,
  add column note_text text check (char_length(note_text) <= 200),
  add column added_by uuid references public.profiles (id) on delete set null,
  add constraint penalties_penalty_type_fk foreign key (penalty_type) references public.penalty_types (code);

alter table public.attendance drop constraint attendance_status_check;
alter table public.attendance
  add constraint attendance_status_check check (status in ('on_time', 'last_minute', 'late', 'walk_in'));

-- ============================================================
-- 4) APPEALS AND PENALTY DATA ON CANCELLATION REQUESTS
-- ============================================================
create table public.penalty_appeals (
  id uuid primary key default gen_random_uuid(),
  penalty_id uuid not null references public.penalties (id) on delete cascade,
  member_id uuid not null references public.profiles (id) on delete cascade,
  note text not null check (char_length(note) between 3 and 500),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'withdrawn')),
  created_at timestamptz not null default now(),
  decided_by uuid references public.profiles (id) on delete set null,
  decided_at timestamptz,
  decision_note text check (char_length(decision_note) <= 300)
);
-- A penalty can be appealed once, excluding withdrawn appeals.
create unique index penalty_appeals_unique on public.penalty_appeals (penalty_id) where status <> 'withdrawn';
create index penalty_appeals_status_idx on public.penalty_appeals (status, created_at);
create index penalty_appeals_member_idx on public.penalty_appeals (member_id);

alter table public.penalty_appeals enable row level security;
revoke all on public.penalty_appeals from anon, authenticated;
grant select on public.penalty_appeals to authenticated;
create policy penalty_appeals_read on public.penalty_appeals for select to authenticated
  using (member_id = (select auth.uid()) or (select public.is_instructor_or_admin()));

alter table public.cancellation_requests add column penalty_points smallint not null default 0;

-- ============================================================
-- 5) CHECK-IN: EARLY, LAST-MINUTE, AND LATE
-- ============================================================
create or replace function public.check_in(
  p_code text,
  p_latitude double precision default null,
  p_longitude double precision default null,
  p_accuracy double precision default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  a public.settings;
  v_correct text;
  v_code text;
  v_now timestamptz := now();
  v_today date := (now() at time zone 'Europe/Istanbul')::date;
  o record;
  v_location boolean := coalesce(p_latitude between -90 and 90, false) and coalesce(p_longitude between -180 and 180, false);
  v_distance double precision;
  v_invalid int;
  v_existing text;
  v_booked boolean;
  v_status text;
  v_type public.penalty_types;
  v_points int := 0;
  v_reason text;
  v_message text;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'member' then
    raise exception 'Check-in is only for members.';
  end if;

  select * into a from public.settings;
  select code into v_correct from public.qr_settings;
  v_code := upper(regexp_replace(coalesce(p_code, ''), '\s', '', 'g'));

  -- Invalid code attempt limit: eight in ten minutes.
  select count(*) into v_invalid from public.attendance_attempts
  where member_id = v_me.id and not code_valid and attempted_at > v_now - interval '10 minutes';
  if v_invalid >= 8 then
    return jsonb_build_object('result', 'rejected', 'message', 'Too many invalid code attempts. Try again in a few minutes.');
  end if;

  if v_location and a.facility_latitude is not null then
    v_distance := public.distance_meters(p_latitude, p_longitude, a.facility_latitude, a.facility_longitude);
  end if;

  if v_code is distinct from v_correct then
    perform public.log_attendance_attempt(v_me.id, false, null, null, p_latitude, p_longitude, p_accuracy, v_distance, 'rejected', 'Invalid code');
    return jsonb_build_object('result', 'rejected', 'message', 'Invalid code. Check the six-digit code on the poster or scan the QR code again.');
  end if;

  -- Location check blocks only when enabled; otherwise coordinates are recorded without blocking.
  if a.location_check then
    if not v_location then
      v_reason := 'Location unavailable';
      v_message := 'Your location could not be obtained. Enable location permission and try check-in again.';
    elsif p_accuracy is not null and p_accuracy > a.location_accuracy_m then
      v_reason := 'Low location accuracy';
      v_message := format('Location accuracy is low (±%s m). Move outdoors, wait a few seconds, and try again.', round(p_accuracy::numeric));
    elsif v_distance > a.location_radius_m then
      v_reason := 'Too far from facility';
      v_message := format('You are about %s m from the facility. Check-in is only available at the facility.', round(v_distance::numeric, -1));
    end if;
    if v_reason is not null then
      perform public.log_attendance_attempt(v_me.id, true, null, null, p_latitude, p_longitude, p_accuracy, v_distance, 'rejected', v_reason);
      return jsonb_build_object('result', 'rejected', 'message', v_message, 'location_issue', true);
    end if;
  end if;

  -- Choose an open check-in session where the member is booked, or the nearest starting session.
  select d.id as class_id, d.name, d.start_time, public.session_starts_at(v_today, d.start_time) as bas
  into o
  from public.classes d
  where d.active
    and d.weekday = extract(isodow from v_today)::int
    and (d.class_date is null or d.class_date = v_today)
    and v_now >= public.session_starts_at(v_today, d.start_time) - make_interval(mins => a.checkin_opens_min_before)
    and v_now <= public.session_starts_at(v_today, d.start_time) + make_interval(mins => a.checkin_closes_min_after)
  order by public.is_booked_for_session(v_me.id, d.id, v_today, public.session_starts_at(v_today, d.start_time)) desc,
           abs(extract(epoch from (v_now - public.session_starts_at(v_today, d.start_time))))
  limit 1;

  if not found then
    perform public.log_attendance_attempt(v_me.id, true, null, v_today, p_latitude, p_longitude, p_accuracy, v_distance, 'rejected', 'No open class');
    return jsonb_build_object('result', 'rejected',
      'message', format('No class is currently open for check-in. Check-in opens %s minutes before class and closes %s minutes after.',
                      a.checkin_opens_min_before, a.checkin_closes_min_after));
  end if;

  select y.status into v_existing from public.attendance y
  where y.class_id = o.class_id and y.session_date = v_today and y.member_id = v_me.id;
  if found then
    perform public.log_attendance_attempt(v_me.id, true, o.class_id, v_today, p_latitude, p_longitude, p_accuracy, v_distance, 'already', v_existing);
    return jsonb_build_object('result', 'already', 'status', v_existing, 'class_name', o.name, 'time', to_char(o.start_time, 'HH24:MI'),
      'message', 'You have already checked in for this class.');
  end if;

  v_booked := public.is_booked_for_session(v_me.id, o.class_id, v_today, o.bas);
  if not v_booked then
    v_status := 'walk_in';
  elsif v_now <= o.bas - make_interval(mins => a.on_time_min_before) then
    v_status := 'on_time';
  elsif v_now <= o.bas then
    v_status := 'last_minute';
  else
    v_status := 'late';
  end if;

  if v_status in ('last_minute', 'late') then
    v_type := public.get_penalty_type(v_status);
    v_points := coalesce(v_type.points, 0);
  end if;

  insert into public.attendance (class_id, session_date, member_id, source, added_by, status, scanned_at, latitude, longitude, accuracy_m, distance_m)
  values (o.class_id, v_today, v_me.id, 'qr', v_me.id, v_status, v_now, p_latitude, p_longitude, p_accuracy, v_distance);

  if v_points > 0 then
    insert into public.penalties (member_id, class_id, session_date, penalty_type, points, sanction)
    values (v_me.id, o.class_id, v_today, v_status, v_points, v_type.sanction)
    on conflict (class_id, session_date, member_id) do nothing;
  end if;

  perform public.log_attendance_attempt(v_me.id, true, o.class_id, v_today, p_latitude, p_longitude, p_accuracy, v_distance, 'accepted', v_status);

  return jsonb_build_object('result', 'ok', 'status', v_status, 'points', v_points, 'class_name', o.name,
    'time', to_char(o.start_time, 'HH24:MI'),
    'message', case
      when v_status = 'on_time' then 'Check-in recorded. Enjoy your training!'
      when v_status = 'last_minute' and v_points > 0 then
        format('Check-in recorded, but you were expected %s minutes early: %s penalty points were added.', a.on_time_min_before, v_points)
      when v_status = 'late' and v_points > 0 then format('You received %s penalty points for arriving late.', v_points)
      when v_status in ('last_minute', 'late') then 'Check-in recorded (late arrival).'
      else 'You were not booked for this class; your attendance was recorded as a walk-in.' end);
end;
$$;

-- ============================================================
-- 6) PROCESS NO-SHOWS (points from penalty types)
-- ============================================================
create or replace function public.process_no_shows()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.settings;
  v_type public.penalty_types;
  n int;
  v_today date := (now() at time zone 'Europe/Istanbul')::date;
begin
  select * into a from public.settings;
  v_type := public.get_penalty_type('no_show');
  if v_type.points = 0 then
    return 0;
  end if;

  with sessions as (
    select d.id as class_id, g.t::date as session_date,
           public.session_starts_at(g.t::date, d.start_time) as bas
    from generate_series(
           greatest((a.penalties_start_at at time zone 'Europe/Istanbul')::date, v_today - 60)::timestamp,
           v_today::timestamp, interval '1 day') g(t)
    join public.classes d
      on d.weekday = extract(isodow from g.t)::int and (d.class_date is null or d.class_date = g.t::date)
  )
  insert into public.penalties (member_id, class_id, session_date, penalty_type, points, sanction)
  select distinct k.member_id, o.class_id, o.session_date, 'no_show', v_type.points, v_type.sanction
  from sessions o
  join public.bookings k
    on k.class_id = o.class_id
   and ((k.booking_type = 'single' and k.session_date = o.session_date) or (k.booking_type = 'weekly' and k.start_date <= o.session_date))
  join public.profiles p on p.id = k.member_id and p.active and p.role = 'member'
  where o.bas >= a.penalties_start_at
    and o.bas + make_interval(mins => a.checkin_closes_min_after) < now()
    and (k.status = 'approved'
         or (k.status = 'cancelled' and k.decided_at is not null and k.cancelled_by = k.member_id and k.cancelled_at >= o.bas))
    and not exists (select 1 from public.booking_exceptions i where i.booking_id = k.id and i.session_date = o.session_date)
    and not exists (select 1 from public.attendance y where y.class_id = o.class_id and y.session_date = o.session_date and y.member_id = k.member_id)
  on conflict (class_id, session_date, member_id) do nothing;

  get diagnostics n = row_count;
  return n;
end;
$$;

-- ============================================================
-- 7) MEMBER ATTENDANCE HISTORY (including late and last-minute penalties)
-- ============================================================
create or replace function public.my_attendance()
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
      on c.class_id = y.class_id and c.session_date = y.session_date and c.member_id = y.member_id and c.penalty_type in ('last_minute', 'late')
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
-- 8) INSTRUCTOR / ADMINISTRATOR: PENALTY SUMMARY
-- ============================================================
drop function public.penalty_summary();
create function public.penalty_summary()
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

-- ============================================================
-- 9) PENALTY NOTIFICATION (all types)
-- ============================================================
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
      v_what || ': ' || v_name || ' because of ' || new.points || ' penalty points were added.'
        || coalesce(' Sanction: ' || new.sanction || '.', '')
        || coalesce(' Not: ' || new.note_text, ''),
      '/my-penalty-points.html', null);
  elsif old.status = 'active' and new.status = 'excused' then
    perform public.send_notification(array[new.member_id], 'penalty_excused', 'Your penalty was removed',
      v_what || ': ' || v_name || ' because of ' || new.points || ' point penalty was removed.',
      '/my-penalty-points.html', null);
  end if;
  return new;
end;
$$;

-- ============================================================
-- 10) CANCELLATION REQUEST: closed after class starts; choose penalty when approving.
-- ============================================================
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
  if p_session_date > v_today + 62 then
    raise exception 'Requests can be submitted at most two months ahead.';
  end if;
  v_start := public.session_starts_at(p_session_date, v_class.start_time);
  if now() >= v_start then
    raise exception 'A cancellation request cannot be submitted after the class starts. If you received penalty points, you can appeal on the My Penalty Points page.';
  end if;

  select k.* into v_booking from public.bookings k
  where k.class_id = p_class_id and k.member_id = v_me.id
    and ((k.booking_type = 'single' and k.session_date = p_session_date) or (k.booking_type = 'weekly' and k.start_date <= p_session_date))
    and k.status = 'approved'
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
  values (v_booking.id, v_me.id, p_class_id, p_session_date, v_note, now() > public.cancellation_deadline_at(p_session_date), false)
  returning id into v_id;
  return v_id;
end;
$$;

-- Decision: when p_apply_penalty is true, add a cancellation penalty (late points if past deadline); otherwise waive it.
drop function public.decide_cancellation_request(uuid, boolean, text);
create function public.decide_cancellation_request(p_request_id uuid, p_approve boolean, p_note text default null, p_apply_penalty boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_request public.cancellation_requests;
  v_booking public.bookings;
  v_type public.penalty_types;
  v_points smallint := 0;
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
  -- the member receives only the approval notice, including penalty points if any.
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

    if p_apply_penalty then
      v_type := public.get_penalty_type(case when v_request.deadline_passed then 'late_cancellation' else 'cancellation' end);
      v_points := v_type.points;
    end if;
    if v_points > 0 then
      -- Replace an earlier penalty for the session, such as a no-show while the request awaited a decision.
      insert into public.penalties (member_id, class_id, session_date, penalty_type, points, sanction, added_by)
      values (v_request.member_id, v_request.class_id, v_request.session_date, v_type.code, v_type.points, v_type.sanction, v_me.id)
      on conflict (class_id, session_date, member_id) do update
        set penalty_type = excluded.penalty_type, points = excluded.points, sanction = excluded.sanction, status = 'active',
            excuse_note = null, decided_by = null, added_by = excluded.added_by;
    else
      update public.penalties
      set status = 'excused', excuse_note = left('Cancellation request approved: ' || v_request.note, 200), decided_by = v_me.id
      where class_id = v_request.class_id and session_date = v_request.session_date and member_id = v_request.member_id and status = 'active';
    end if;
  end if;

  perform set_config('flexpass.silent', '', true);

  update public.cancellation_requests
  set status = case when p_approve then 'approved' else 'rejected' end,
      decided_by = v_me.id,
      decided_at = now(),
      decision_note = nullif(left(trim(coalesce(p_note, '')), 300), ''),
      penalty_points = v_points
  where id = p_request_id;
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
                        || case when new.penalty_points > 0 then ' Cancellation penalty: ' || new.penalty_points || ' penalty points.' else '' end
                   else ' request was rejected; your booking remains active.' end
        || coalesce(' Not: ' || new.decision_note, ''),
      '/my-booking-status.html', new.booking_id);
  end if;
  return new;
end;
$$;

-- ============================================================
-- 11) LEAVING A WEEKLY BOOKING: penalize the next class if its deadline passed.
-- ============================================================
create or replace function public.cancel_booking(p_booking_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_booking public.bookings;
  v_class public.classes;
  v_type public.penalty_types;
  v_session_date date;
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

  -- If a member leaves after the next class deadline, add a cancellation penalty for that date.
  if v_booking.status = 'approved' and v_booking.booking_type = 'weekly' and v_booking.member_id = v_me.id then
    select * into v_class from public.classes where id = v_booking.class_id;
    if v_class.active and v_class.class_date is null then
      v_session_date := public.next_session_date(v_class.weekday, v_class.start_time);
      if v_session_date >= v_booking.start_date
         and now() > public.cancellation_deadline_at(v_session_date)
         and not exists (select 1 from public.booking_exceptions i where i.booking_id = v_booking.id and i.session_date = v_session_date) then
        v_type := public.get_penalty_type('late_cancellation');
        if v_type.points > 0 then
          insert into public.penalties (member_id, class_id, session_date, penalty_type, points, sanction)
          values (v_me.id, v_booking.class_id, v_session_date, v_type.code, v_type.points, v_type.sanction)
          on conflict (class_id, session_date, member_id) do nothing;
        end if;
      end if;
    end if;
  end if;

  return v_booking.status = 'approved' and v_booking.member_id = v_me.id;
end;
$$;

-- ============================================================
-- 12) MANUAL PENALTY ADDITION (staff)
-- ============================================================
create function public.add_penalties(p_member_ids uuid[], p_penalty_type text, p_session_date date, p_note text default null)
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
    raise exception 'Penalties can be added to at most 50 members at once.';
  end if;
  select * into v_type from public.penalty_types where code = p_penalty_type and not automatic and active;
  if v_type.code is null then
    raise exception 'Invalid penalty type.';
  end if;
  if v_type.points < 1 then
    raise exception 'This penalty type has zero points; set its points in Settings first.';
  end if;
  if p_session_date is null or p_session_date > v_today or p_session_date < v_today - 90 then
    raise exception 'The date must be within the past 90 days and cannot be in the future.';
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
    raise exception 'One of the selected members was not found or is inactive; no penalties were added.';
  end if;
  return n;
end;
$$;

-- ============================================================
-- 13) PENALTY TYPE MANAGEMENT (staff)
-- ============================================================
create function public.add_penalty_type(p_name text, p_points int, p_sanction text default null)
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
    raise exception 'Penalty name must be 2-80 characters.';
  end if;
  if p_points is null or p_points not between 1 and 100 then
    raise exception 'Penalty points must be between 1 and 100.';
  end if;
  if char_length(coalesce(v_sanction, '')) > 200 then
    raise exception 'The sanction text can be at most 200 characters.';
  end if;
  v_code := 'custom_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10);
  insert into public.penalty_types (code, name, points, sanction, automatic, sort)
  values (v_code, v_name, p_points, v_sanction, false,
          200 + (select count(*)::int from public.penalty_types where not automatic));
  return v_code;
end;
$$;

-- Automatic types allow points and sanction changes; manual types also allow name and active status.
create function public.update_penalty_type(p_code text, p_name text, p_points int, p_sanction text, p_active boolean)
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
    raise exception 'Penalty points must be between 0 and 100.';
  end if;
  if char_length(coalesce(v_sanction, '')) > 200 then
    raise exception 'The sanction text can be at most 200 characters.';
  end if;

  if v_type.automatic then
    update public.penalty_types set points = p_points, sanction = v_sanction where code = p_code;
  else
    if char_length(v_name) not between 2 and 80 then
      raise exception 'Penalty name must be 2-80 characters.';
    end if;
    if p_points < 1 then
      raise exception 'A manual penalty type must have at least 1 point (deactivate it if it should not be used).';
    end if;
    update public.penalty_types
    set name = v_name, points = p_points, sanction = v_sanction, active = coalesce(p_active, true)
    where code = p_code;
  end if;
end;
$$;

-- Staff can change check-in timing; points now come from penalty types.
drop function public.save_attendance_settings(int, int, int, int, int);
create function public.save_attendance_settings(p_opens_min_before int, p_on_time_min_before int, p_closes_min_after int)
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
  if p_opens_min_before not between 0 and 180 then raise exception 'Check-in opening time must be 0-180 minutes.'; end if;
  if p_on_time_min_before not between 0 and 60 then raise exception 'The on-time early arrival window must be 0-60 minutes.'; end if;
  if p_on_time_min_before > p_opens_min_before then raise exception 'The on-time early arrival window cannot exceed the check-in opening window.'; end if;
  if p_closes_min_after not between 0 and 120 then raise exception 'Check-in closing time must be 0-120 minutes.'; end if;
  update public.settings
  set checkin_opens_min_before = p_opens_min_before, on_time_min_before = p_on_time_min_before, checkin_closes_min_after = p_closes_min_after;
end;
$$;

-- ============================================================
-- 14) APPEALS: members submit; staff decide.
-- ============================================================
create function public.submit_penalty_appeal(p_penalty_id uuid, p_note text)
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
    raise exception 'Only members can submit appeals.';
  end if;
  if char_length(v_note) < 3 then
    raise exception 'Briefly explain your appeal (at least 3 characters).';
  end if;
  if char_length(v_note) > 500 then
    raise exception 'The note can be at most 500 characters.';
  end if;
  select * into v_penalty from public.penalties where id = p_penalty_id and member_id = v_me.id;
  if v_penalty.id is null then
    raise exception 'Penalty not found.';
  end if;
  if v_penalty.status <> 'active' then
    raise exception 'This penalty has already been removed; no appeal is needed.';
  end if;
  if now() > v_penalty.created_at + interval '14 days' then
    raise exception 'The appeal deadline has passed (14 days after the penalty).';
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

create function public.withdraw_penalty_appeal(p_appeal_id uuid)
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

-- Approval excuses the penalty; rejection leaves it active.
create function public.decide_penalty_appeal(p_appeal_id uuid, p_approve boolean, p_note text default null)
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

  -- Suppress the penalty removal notice; notify the member only of the appeal result.
  perform set_config('flexpass.silent', '1', true);
  if p_approve then
    update public.penalties
    set status = 'excused', excuse_note = left('Appeal approved: ' || v_appeal.note, 200), decided_by = v_me.id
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

create function public.penalty_appeal_notification()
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
      case when new.status = 'approved' then 'Your appeal was approved' else 'Your appeal was rejected' end,
      v_what || case when new.status = 'approved' then ': your appeal was approved and the penalty points were removed.'
                   else ': your appeal was rejected and the penalty points remain.' end
        || coalesce(' Not: ' || new.decision_note, ''),
      '/my-penalty-points.html', null);
  end if;
  return new;
end;
$$;

create trigger penalty_appeals_notification
  after insert or update of status on public.penalty_appeals
  for each row execute function public.penalty_appeal_notification();

-- ============================================================
-- 15) FUNCTION PERMISSIONS
-- ============================================================
revoke all on function
  public.get_penalty_type(text),
  public.penalty_summary(),
  public.decide_cancellation_request(uuid, boolean, text, boolean),
  public.add_penalties(uuid[], text, date, text),
  public.add_penalty_type(text, int, text),
  public.update_penalty_type(text, text, int, text, boolean),
  public.save_attendance_settings(int, int, int),
  public.submit_penalty_appeal(uuid, text),
  public.withdraw_penalty_appeal(uuid),
  public.decide_penalty_appeal(uuid, boolean, text),
  public.penalty_appeal_notification()
from public, anon, authenticated;

grant execute on function
  public.penalty_summary(),
  public.decide_cancellation_request(uuid, boolean, text, boolean),
  public.add_penalties(uuid[], text, date, text),
  public.add_penalty_type(text, int, text),
  public.update_penalty_type(text, text, int, text, boolean),
  public.save_attendance_settings(int, int, int),
  public.submit_penalty_appeal(uuid, text),
  public.withdraw_penalty_appeal(uuid),
  public.decide_penalty_appeal(uuid, boolean, text)
to authenticated;
