-- Privacy and consent hardening
--   * profiles: privacy_consent_at, location_consent + accept_privacy_consent() RPC
--   * check_in requires location consent when location checks are enabled; coordinates are not stored without consent.
--   * facility_members exposes phone numbers only to staff.
--   * admin_notes can only be read by administrators.
--   * memberships_daily reminders show plan name and end date rather than the membership ID.

alter table public.profiles add column privacy_consent_at timestamptz;
alter table public.profiles add column location_consent boolean not null default false;
-- Writes go through accept_privacy_consent() as a security definer; direct update permission is not granted.

create function public.accept_privacy_consent(p_location_consent boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_me public.profiles;
begin
  v_me := public.caller_profile();
  update public.profiles
     set privacy_consent_at = coalesce(privacy_consent_at, now()),
         location_consent = coalesce(p_location_consent, false)
   where id = v_me.id;
end;
$$;
revoke all on function public.accept_privacy_consent(boolean) from public, anon, authenticated;
grant execute on function public.accept_privacy_consent(boolean) to authenticated;

create or replace function public.facility_members()
returns table (id uuid, full_name text, phone text, about text, photo_path text, role text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare v_me public.profiles;
begin
  v_me := public.caller_profile();
  return query
  select p.id, p.full_name,
         case when v_me.role in ('admin','instructor') then p.phone else null end,
         p.about, p.photo_path, p.role
  from public.profiles p
  where p.active
  order by p.full_name;
end;
$$;

drop policy admin_notes_read on public.admin_notes;
create policy admin_notes_read on public.admin_notes
  for select to authenticated
  using ((select public.is_admin()));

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
  v_membership uuid;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'member' then
    raise exception 'Members only';
  end if;
  -- Without location consent, coordinates are neither processed nor stored.
  if not v_me.location_consent then
    v_location := false; p_latitude := null; p_longitude := null; p_accuracy := null;
  end if;
  select id into v_membership from public.memberships
    where member_id=v_me.id and status='active' and v_today between start_date and end_date for update;
  if v_membership is null then
    return jsonb_build_object('result','rejected','message','No active membership');
  end if;

  select * into a from public.settings;
  select code into v_correct from public.qr_settings;
  v_code := upper(regexp_replace(coalesce(p_code, ''), '\s', '', 'g'));

  -- Invalid code attempt limit: eight in ten minutes.
  select count(*) into v_invalid from public.attendance_attempts
  where member_id = v_me.id and not code_valid and attempted_at > v_now - interval '10 minutes';
  if v_invalid >= 8 then
    return jsonb_build_object('result', 'rejected', 'message', 'Too many invalid code attempts. Please try again in a few minutes.');
  end if;

  if v_location and a.facility_latitude is not null then
    v_distance := public.distance_meters(p_latitude, p_longitude, a.facility_latitude, a.facility_longitude);
  end if;

  if v_code is distinct from v_correct then
    perform public.log_attendance_attempt(v_me.id, false, null, null, p_latitude, p_longitude, p_accuracy, v_distance, 'rejected', 'Invalid code');
    return jsonb_build_object('result', 'rejected', 'message', 'Invalid code. Check the six-digit code or QR poster and try again.');
  end if;

  -- Location checks block only when enabled; otherwise coordinates are only recorded.
  if a.location_check then
    if not v_me.location_consent then
      perform public.log_attendance_attempt(v_me.id, true, null, null, null, null, null, null, 'rejected', 'Location consent missing');
      return jsonb_build_object('result', 'rejected', 'message', 'Location consent required — update it in Profile', 'location_issue', true);
    end if;
    if not v_location then
      v_reason := 'Location unavailable';
      v_message := 'Location unavailable. Allow location access and try again.';
    elsif p_accuracy is not null and p_accuracy > a.location_accuracy_m then
      v_reason := 'Location accuracy too low';
      v_message := format('Location accuracy is too low (±%s m). Move outdoors and try again.', round(p_accuracy::numeric));
    elsif v_distance > a.location_radius_m then
      v_reason := 'Too far from the facility';
      v_message := format('You are about %s m from the facility. Check-in is only available on site.', round(v_distance::numeric, -1));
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
    perform public.log_attendance_attempt(v_me.id, true, null, v_today, p_latitude, p_longitude, p_accuracy, v_distance, 'rejected', 'No open session');
    return jsonb_build_object('result', 'rejected',
      'message', format('No session is open for check-in. Check-in opens %s minutes before and closes %s minutes after the start.',
                      a.checkin_opens_min_before, a.checkin_closes_min_after));
  end if;

  select y.status into v_existing from public.attendance y
  where y.class_id = o.class_id and y.session_date = v_today and y.member_id = v_me.id;
  if found then
    perform public.log_attendance_attempt(v_me.id, true, o.class_id, v_today, p_latitude, p_longitude, p_accuracy, v_distance, 'already', v_existing);
    return jsonb_build_object('result', 'already', 'status', v_existing, 'class_name', o.name, 'time', to_char(o.start_time, 'HH24:MI'),
      'message', 'You have already checked in for this session.');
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
  perform public.membership_credit_use(v_me.id,v_today);

  return jsonb_build_object('result', 'ok', 'status', v_status, 'points', v_points, 'class_name', o.name,
    'time', to_char(o.start_time, 'HH24:MI'),
    'message', case
      when v_status = 'on_time' then 'Check-in recorded. Enjoy your session!'
      when v_status = 'last_minute' and v_points > 0 then
        format('Check-in recorded, but you needed to arrive %s minutes early: %s penalty points.', a.on_time_min_before, v_points)
      when v_status = 'late' and v_points > 0 then format('You received %s penalty points for arriving late.', v_points)
      when v_status in ('last_minute', 'late') then 'Check-in recorded (late arrival).'
      else 'Check-in recorded as an unregistered attendee.' end);
end;
$$;

create or replace function public.memberships_daily()
returns void language plpgsql security definer set search_path = '' as $$
declare v_today date := (now() at time zone 'Europe/Istanbul')::date; m public.memberships; v_plan text; v_text text;
begin
  -- pg_cron and service role only. Never expose this mutation to authenticated users.
  if auth.uid() is not null then raise exception 'Service only'; end if;
  for m in select * from public.memberships where status in ('active','frozen') and frozen_until<v_today for update loop
    update public.memberships set status='active',frozen_from=null,frozen_until=null where id=m.id;
    if m.status='frozen' then
      perform public.send_notification(array[m.member_id],'membership_unfrozen','Membership unfrozen',
        'Your membership is active again.','/my-membership.html');
    end if;
  end loop;
  for m in select * from public.memberships where status='active' and frozen_from<=v_today
    and frozen_until>=v_today for update loop
    update public.memberships set status='frozen' where id=m.id;
    perform public.send_notification(array[m.member_id],'membership_frozen','Membership frozen',
      'Your scheduled membership freeze has started.','/my-membership.html');
  end loop;
  for m in select * from public.memberships where status in ('active','frozen')
    and (end_date<v_today or credits_left=0) for update loop
    update public.memberships set status='expired' where id=m.id;
    perform public.send_notification(array[m.member_id],'membership_expired','Membership expired',
      'Your membership has ended. Choose a new plan to continue booking.','/my-membership.html');
  end loop;
  for m in select * from public.memberships where status in ('active','frozen') and end_date=v_today+7 loop
    select name into v_plan from public.membership_plans where id=m.plan_id;
    v_text := 'Your ' || coalesce(v_plan,'membership') || ' membership ends on ' || m.end_date::text || '.';
    if not exists (select 1 from public.notifications where recipient_id=m.member_id and type='membership_expiring'
      and body = v_text) then
      perform public.send_notification(array[m.member_id],'membership_expiring','Membership ending soon',
        v_text,'/my-membership.html');
    end if;
  end loop;
end;
$$;
