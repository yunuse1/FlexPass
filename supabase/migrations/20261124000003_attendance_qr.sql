-- Stage 3: QR attendance, location checks, and penalty points.
--
-- Flow: poster QR/code to check_in() with server-side code, location, time, and booking checks, then attendance and any penalty.
-- process_no_shows() creates no-show penalties for closed sessions with approved bookings but no check-in.
--   It runs every ten minutes in the database and when pages open; repeated runs are safe.

-- ============================================================
-- 1) SETTINGS
-- ============================================================
alter table public.settings
  add column checkin_opens_min_before smallint not null default 30 check (checkin_opens_min_before between 0 and 180),
  add column on_time_min_after smallint not null default 5 check (on_time_min_after between 0 and 60),
  add column checkin_closes_min_after smallint not null default 10 check (checkin_closes_min_after between 0 and 120),
  add column late_points smallint not null default 5 check (late_points between 0 and 100),
  add column no_show_points smallint not null default 10 check (no_show_points between 0 and 100),
  add column location_check boolean not null default false,
  add column facility_latitude double precision check (facility_latitude between -90 and 90),
  add column facility_longitude double precision check (facility_longitude between -180 and 180),
  add column location_radius_m integer not null default 150 check (location_radius_m between 20 and 5000),
  add column location_accuracy_m integer not null default 200 check (location_accuracy_m between 20 and 5000),
  add column penalties_start_at timestamptz not null default now();

alter table public.settings add constraint settings_late_order check (checkin_closes_min_after >= on_time_min_after);
alter table public.settings add constraint settings_location_coordinates
  check (not location_check or (facility_latitude is not null and facility_longitude is not null));

-- Only administrators change location settings through the settings_update policy.
grant update (location_check, facility_latitude, facility_longitude, location_radius_m, location_accuracy_m, penalties_start_at)
  on public.settings to authenticated;

-- ============================================================
-- 2) QR CODE (private; browser cannot read it; administrator function only)
-- ============================================================
create function public.generate_code()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  a constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';  -- exclude ambiguous characters (0/O and 1/I)
  b bytea := decode(replace(gen_random_uuid()::text, '-', ''), 'hex');
  k text := '';
  i int;
begin
  for i in 0..5 loop
    k := k || substr(a, (get_byte(b, i) % 32) + 1, 1);
  end loop;
  return k;
end;
$$;

create table public.qr_settings (
  id boolean primary key default true check (id),
  code text not null check (code ~ '^[A-Z0-9]{6}$'),
  changed_at timestamptz not null default now()
);
alter table public.qr_settings enable row level security;
revoke all on public.qr_settings from anon, authenticated;
insert into public.qr_settings (code) values (public.generate_code());

-- ============================================================
-- 3) ATTENDANCE, PENALTIES, AND ATTEMPT RECORDS
-- ============================================================
alter table public.attendance
  add column status text not null default 'on_time' check (status in ('on_time', 'late', 'walk_in')),
  add column scanned_at timestamptz,
  add column latitude double precision,
  add column longitude double precision,
  add column accuracy_m real,
  add column distance_m real;

create table public.penalties (
  id uuid primary key default gen_random_uuid(),
  member_id uuid not null references public.profiles (id) on delete cascade,
  class_id uuid not null references public.classes (id),
  session_date date not null,
  penalty_type text not null check (penalty_type in ('late', 'no_show')),
  points smallint not null check (points >= 0),
  status text not null default 'active' check (status in ('active', 'excused')),
  excuse_note text,
  decided_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  constraint penalties_session_uk unique (class_id, session_date, member_id)
);
create index penalties_member_idx on public.penalties (member_id, status);

create table public.attendance_attempts (
  id bigint generated always as identity primary key,
  member_id uuid not null references public.profiles (id) on delete cascade,
  attempted_at timestamptz not null default now(),
  code_valid boolean not null,
  class_id uuid,
  session_date date,
  latitude double precision,
  longitude double precision,
  accuracy_m real,
  distance_m real,
  result text not null,
  reason text
);
create index attendance_attempts_member_idx on public.attendance_attempts (member_id, attempted_at desc);

alter table public.penalties enable row level security;
alter table public.attendance_attempts enable row level security;
revoke all on public.penalties, public.attendance_attempts from anon, authenticated;
grant select on public.penalties, public.attendance_attempts to authenticated;

-- Members see their own penalties; staff see all. Writes use functions only.
create policy penalties_read on public.penalties for select to authenticated
  using (member_id = (select auth.uid()) or (select public.is_instructor_or_admin()));
-- Only staff see check-in attempts.
create policy attendance_attempts_read on public.attendance_attempts for select to authenticated
  using ((select public.is_instructor_or_admin()));

-- ============================================================
-- 4) HELPER FUNCTIONS
-- ============================================================

-- Distance between two coordinates in meters.
create function public.distance_meters(
  a_latitude double precision, a_longitude double precision, b_latitude double precision, b_longitude double precision)
returns double precision
language sql
immutable
set search_path = ''
as $$
  select 2 * 6371000 * asin(least(1, sqrt(
    power(sin(radians(b_latitude - a_latitude) / 2), 2) +
    cos(radians(a_latitude)) * cos(radians(b_latitude)) * power(sin(radians(b_longitude - a_longitude) / 2), 2))));
$$;

-- Was the member booked for that session?
--   An approved booking, or one cancelled by the member after the session started.
--   A member with a cannot-attend notice does not count as booked.
create function public.is_booked_for_session(p_member_id uuid, p_class_id uuid, p_session_date date, p_starts_at timestamptz)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.bookings k
    where k.class_id = p_class_id and k.member_id = p_member_id
      and ((k.booking_type = 'single' and k.session_date = p_session_date) or (k.booking_type = 'weekly' and k.start_date <= p_session_date))
      and (k.status = 'approved'
           or (k.status = 'cancelled' and k.decided_at is not null and k.cancelled_by = k.member_id and k.cancelled_at >= p_starts_at))
      and not exists (select 1 from public.booking_exceptions i where i.booking_id = k.id and i.session_date = p_session_date)
  );
$$;

create function public.log_attendance_attempt(
  p_member_id uuid, p_code_valid boolean, p_class_id uuid, p_session_date date,
  p_latitude double precision, p_longitude double precision, p_accuracy double precision, p_distance double precision,
  p_result text, p_reason text)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.attendance_attempts (member_id, code_valid, class_id, session_date, latitude, longitude, accuracy_m, distance_m, result, reason)
  values (p_member_id, p_code_valid, p_class_id, p_session_date, p_latitude, p_longitude, p_accuracy, p_distance, p_result, p_reason);
$$;

-- ============================================================
-- 5) CHECK-IN (member)
-- ============================================================
create function public.check_in(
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

  -- Location checks block only when enabled; otherwise coordinates are only recorded.
  if a.location_check then
    if not v_location then
      v_reason := 'Location unavailable';
      v_message := 'Your location could not be obtained. Enable location permission and try check-in again.';
    elsif p_accuracy is not null and p_accuracy > a.location_accuracy_m then
      v_reason := 'Low location accuracy';
      v_message := format('Location accuracy is low (±%s m). Move outdoors, wait a few seconds, and try again.', round(p_accuracy));
    elsif v_distance > a.location_radius_m then
      v_reason := 'Too far from facility';
      v_message := format('You are about %s m from the facility. Check-in is only available at the facility.', round(v_distance, -1));
    end if;
    if v_reason is not null then
      perform public.log_attendance_attempt(v_me.id, true, null, null, p_latitude, p_longitude, p_accuracy, v_distance, 'rejected', v_reason);
      return jsonb_build_object('result', 'rejected', 'message', v_message, 'location_issue', true);
    end if;
  end if;

  -- Choose an open check-in session where the member is booked, or the one starting soonest.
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
  elsif v_now <= o.bas + make_interval(mins => a.on_time_min_after) then
    v_status := 'on_time';
  else
    v_status := 'late';
    v_points := a.late_points;
  end if;

  insert into public.attendance (class_id, session_date, member_id, source, added_by, status, scanned_at, latitude, longitude, accuracy_m, distance_m)
  values (o.class_id, v_today, v_me.id, 'qr', v_me.id, v_status, v_now, p_latitude, p_longitude, p_accuracy, v_distance);

  if v_points > 0 then
    insert into public.penalties (member_id, class_id, session_date, penalty_type, points)
    values (v_me.id, o.class_id, v_today, 'late', v_points)
    on conflict (class_id, session_date, member_id) do nothing;
  end if;

  perform public.log_attendance_attempt(v_me.id, true, o.class_id, v_today, p_latitude, p_longitude, p_accuracy, v_distance, 'accepted', v_status);

  return jsonb_build_object('result', 'ok', 'status', v_status, 'points', v_points, 'class_name', o.name,
    'time', to_char(o.start_time, 'HH24:MI'),
    'message', case v_status
      when 'on_time' then 'Check-in recorded. Enjoy your training!'
      when 'late' then format('You received %s penalty points for arriving late.', v_points)
      else 'You were not booked for this class; your attendance was recorded as a walk-in.' end);
end;
$$;

-- ============================================================
-- 6) PROCESS NO-SHOWS (approved bookings with no check-in)
-- ============================================================
create function public.process_no_shows()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.settings;
  n int;
  v_today date := (now() at time zone 'Europe/Istanbul')::date;
begin
  select * into a from public.settings;
  if a.no_show_points = 0 then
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
  insert into public.penalties (member_id, class_id, session_date, penalty_type, points)
  select distinct k.member_id, o.class_id, o.session_date, 'no_show', a.no_show_points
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
-- 7) MEMBER: OWN ATTENDANCE AND PENALTY TOTAL
-- ============================================================
create function public.my_attendance()
returns table (
  session_date date, class_name text, start_time time, status text,
  penalty_id uuid, points smallint, penalty_status text, excuse_note text, scanned_at timestamptz)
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
  select * from (
    select y.session_date, d.name, d.start_time, y.status, c.id, c.points, c.status, c.excuse_note, y.scanned_at
    from public.attendance y
    join public.classes d on d.id = y.class_id
    left join public.penalties c
      on c.class_id = y.class_id and c.session_date = y.session_date and c.member_id = y.member_id and c.penalty_type = 'late'
    where y.member_id = v_me.id
    union all
    select c.session_date, d.name, d.start_time, 'no_show', c.id, c.points, c.status, c.excuse_note, null::timestamptz
    from public.penalties c
    join public.classes d on d.id = c.class_id
    where c.member_id = v_me.id and c.penalty_type = 'no_show'
      and not exists (select 1 from public.attendance y where y.class_id = c.class_id and y.session_date = c.session_date and y.member_id = c.member_id)
  ) x
  order by 1 desc, 3 desc
  limit 120;
end;
$$;

create function public.my_penalty_total()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_total int;
begin
  v_me := public.caller_profile();
  perform public.process_no_shows();
  select coalesce(sum(points), 0)::int into v_total from public.penalties where member_id = v_me.id and status = 'active';
  return v_total;
end;
$$;

-- ============================================================
-- 8) STAFF: PENALTY SUMMARY, EXCUSES, SETTINGS, AND QR CODE
-- ============================================================
create function public.penalty_summary()
returns table (member_id uuid, full_name text, total int, late_count int, no_show_count int, excused_count int)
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
         (count(c.id) filter (where c.penalty_type = 'late' and c.status = 'active'))::int,
         (count(c.id) filter (where c.penalty_type = 'no_show' and c.status = 'active'))::int,
         (count(c.id) filter (where c.status = 'excused'))::int
  from public.profiles p
  left join public.penalties c on c.member_id = p.id
  where p.active and p.role = 'member'
  group by p.id, p.full_name
  order by 3 desc, p.full_name;
end;
$$;

-- Excuse a penalty when p_active is false or restore it when true.
create function public.set_penalty_status(p_penalty_id uuid, p_active boolean, p_note text default null)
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

-- Staff can change attendance timing and points.
create function public.save_attendance_settings(
  p_opens_min_before int, p_on_time_min_after int, p_closes_min_after int, p_late_points int, p_no_show_points int)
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
  if p_on_time_min_after not between 0 and 60 then raise exception 'The on-time window must be 0-60 minutes.'; end if;
  if p_closes_min_after not between 0 and 120 then raise exception 'The late check-in window must be 0-120 minutes.'; end if;
  if p_closes_min_after < p_on_time_min_after then raise exception 'The late check-in window cannot be shorter than the on-time window.'; end if;
  if p_late_points not between 0 and 100 or p_no_show_points not between 0 and 100 then
    raise exception 'Penalty points must be between 0 and 100.';
  end if;
  update public.settings
  set checkin_opens_min_before = p_opens_min_before, on_time_min_after = p_on_time_min_after, checkin_closes_min_after = p_closes_min_after,
      late_points = p_late_points, no_show_points = p_no_show_points;
end;
$$;

create function public.get_qr_code()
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

create function public.regenerate_qr_code()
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

-- ============================================================
-- 9) TRIGGERS
-- ============================================================

-- Notify the member when a penalty is added or excused.
create function public.penalty_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_class text;
begin
  select name into v_class from public.classes where id = new.class_id;
  if tg_op = 'INSERT' then
    perform public.send_notification(array[new.member_id], 'penalty', 'Penalty points',
      v_class || ' · ' || public.format_date_long(new.session_date) || case new.penalty_type
        when 'late' then ' class because you arrived late: ' else ' class because you did not attend: ' end
        || new.points || ' penalty points were added.', '/my-attendance.html', null);
  elsif old.status = 'active' and new.status = 'excused' then
    perform public.send_notification(array[new.member_id], 'penalty_excused', 'Your excuse was approved',
      v_class || ' · ' || public.format_date_long(new.session_date) || ' in class ' || new.points || ' point penalty was removed.',
      '/my-attendance.html', null);
  end if;
  return new;
end;
$$;

create trigger penalties_notification
  after insert or update of status on public.penalties
  for each row execute function public.penalty_notification();

-- Manual attendance excuses that session's no-show penalty; deleting it restores the penalty.
create function public.manual_attendance_fix_penalty()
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

create trigger attendance_fix_penalty
  after insert or delete on public.attendance
  for each row execute function public.manual_attendance_fix_penalty();

-- ============================================================
-- 10) FUNCTION PERMISSIONS
-- ============================================================
revoke all on function
  public.generate_code(),
  public.distance_meters(double precision, double precision, double precision, double precision),
  public.is_booked_for_session(uuid, uuid, date, timestamptz),
  public.log_attendance_attempt(uuid, boolean, uuid, date, double precision, double precision, double precision, double precision, text, text),
  public.check_in(text, double precision, double precision, double precision),
  public.process_no_shows(),
  public.my_attendance(),
  public.my_penalty_total(),
  public.penalty_summary(),
  public.set_penalty_status(uuid, boolean, text),
  public.save_attendance_settings(int, int, int, int, int),
  public.get_qr_code(),
  public.regenerate_qr_code(),
  public.penalty_notification(),
  public.manual_attendance_fix_penalty()
from public, anon, authenticated;

grant execute on function
  public.check_in(text, double precision, double precision, double precision),
  public.my_attendance(),
  public.my_penalty_total(),
  public.penalty_summary(),
  public.set_penalty_status(uuid, boolean, text),
  public.save_attendance_settings(int, int, int, int, int),
  public.get_qr_code(),
  public.regenerate_qr_code()
to authenticated;
