-- Fix: PostgreSQL lacks round(double precision, integer). A check-in far from the facility
-- returned an error instead of the distance message; cast to numeric before rounding.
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
