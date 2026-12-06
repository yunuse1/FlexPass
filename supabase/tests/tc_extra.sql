-- tc_extra.sql: extra regression run for test cases that had no evidence yet
-- (TC-04, 07, 08, 20, 29, 30, 34, 36, 37, 38, 40, 41, 53, 54, 56, 58, 60, 62, 63, 64, 73, 74).
-- The final exception rolls back ALL fixtures; the result arrives as the error message ("RESULT: n checks, n passed").
-- Run: npx supabase db query --remote --yes -f supabase/tests/tc_extra.sql
-- Check-in sessions are built around "now" (start in 3 minutes, end the same day); no clock guard.

create function pg_temp.as_(p_user uuid, p_sql text) returns text
language plpgsql as $f$
declare v_role text := current_user; v_res text;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
  begin
    if p_sql ~* '^\s*(update|insert|delete)' and p_sql !~* 'returning' then
      execute p_sql;
    else
      execute p_sql into v_res;
    end if;
    perform set_config('role', v_role, true);
    return coalesce(v_res, '');
  exception when others then
    perform set_config('role', v_role, true);
    return 'ERROR: ' || sqlerrm;
  end;
end $f$;

create function pg_temp.as_anon(p_sql text) returns text
language plpgsql as $f$
declare v_role text := current_user; v_res text;
begin
  perform set_config('request.jwt.claims', '', true);
  perform set_config('role', 'anon', true);
  begin
    if p_sql ~* '^\s*(update|insert|delete)' and p_sql !~* 'returning' then
      execute p_sql;
    else
      execute p_sql into v_res;
    end if;
    perform set_config('role', v_role, true);
    return coalesce(v_res, '');
  exception when others then
    perform set_config('role', v_role, true);
    return 'ERROR: ' || sqlerrm;
  end;
end $f$;

create function pg_temp.ok(p_name text, p_cond boolean) returns text
language sql as $f$
  select case when p_cond is true then 'PASS ' else '*** FAIL *** ' end || p_name;
$f$;

do $t$
declare
  A  uuid := 'cccccccc-0000-4000-8000-000000000001';
  H  uuid := 'cccccccc-0000-4000-8000-000000000002';
  M  uuid[] := array(select ('cccccccc-0000-4000-8000-0000000001' || lpad(g::text, 2, '0'))::uuid from generate_series(1, 24) g);
  D  date := (now() at time zone 'Europe/Istanbul')::date;
  now_time time := (now() at time zone 'Europe/Istanbul')::time;
  r  text[] := '{}';
  s  text;
  qr_code text;
  pack uuid; unl uuid; dropin uuid; p10 uuid; p3 uuid; p1 uuid; pn uuid;
  c uuid; c2 uuid; c3 uuid; c4 uuid; cl uuid;
  m_id uuid; m_id2 uuid;
  before_end date; v_json jsonb; v_stats jsonb; v_stats2 jsonb;
  v_n int;
begin
  -- ===== fixtures =====
  insert into auth.users (id, email, aud, role)
    select x, 'tcx_' || right(x::text, 4) || '@members.flexpass', 'authenticated', 'authenticated' from unnest(array[A, H] || M) x;
  insert into public.profiles (id, username, full_name, role, must_change_password, privacy_consent_at, location_consent)
    values (A, 'tcx_admin', 'TCX Admin', 'admin', false, now(), true),
           (H, 'tcx_coach', 'TCX Coach', 'instructor', false, now(), true);
  insert into public.profiles (id, username, full_name, role, must_change_password, privacy_consent_at, location_consent)
    select M[g], 'tcx_m' || g, 'TCX Member ' || g, 'member', false, now(), true from generate_series(1, 24) g;
  update public.settings set location_check = false, checkin_opens_min_before = 30, on_time_min_before = 5, checkin_closes_min_after = 10,
    penalties_start_at = now() - interval '2 days';
  select id into pack from public.membership_plans where name = '8-Class Pack';
  select id into unl from public.membership_plans where name = 'Monthly Unlimited';
  select id into dropin from public.membership_plans where name = 'Drop-in';
  p10 := pg_temp.as_(A, $q$select public.plan_save(null, 'TCX Ten Day', 'pack', 10, 5, 100, 5, true, 901)::text$q$)::uuid;
  p3  := pg_temp.as_(A, $q$select public.plan_save(null, 'TCX Three Pack', 'pack', 30, 3, 100, 5, true, 902)::text$q$)::uuid;
  p1  := pg_temp.as_(A, $q$select public.plan_save(null, 'TCX One Pack', 'pack', 30, 1, 100, 5, true, 903)::text$q$)::uuid;

  -- ===== TC-04 date outside membership period =====
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('TCX Class', H, D + 15, '12:00', '13:00', 5) returning id into c;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('TCX Class', H, D + 5, '12:00', '13:00', 5) returning id into c2;
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[1], p10));
  r := r || pg_temp.ok('TC-04 membership of the 10-day plan ends in 9 days',
    (select end_date from public.memberships where member_id = M[1]) = D + 9);
  s := pg_temp.as_(M[1], format('select public.request_booking(%L, ''single'', %L)::text', c, D + 15));
  r := r || pg_temp.ok('TC-04 class 15 days ahead refused (' || s || ')', s like 'ERROR:%No active membership for this date%');
  r := r || pg_temp.ok('TC-04 no booking row created', not exists (select 1 from public.bookings where member_id = M[1]));
  s := pg_temp.as_(M[1], format('select public.request_booking(%L, ''single'', %L)::text', c2, D + 5));
  r := r || pg_temp.ok('TC-04 control: class inside the period accepted', s::jsonb ->> 'full' = 'false');

  -- ===== TC-07 waitlist with pack credits, no credit deducted =====
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('TCX Full', H, D + 4, '12:00', '13:00', 1) returning id into cl;
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[3], unl));
  insert into public.bookings (class_id, member_id, booking_type, session_date, status) values (cl, M[3], 'single', D + 4, 'approved');
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[2], p3));
  s := pg_temp.as_(M[2], format('select public.request_booking(%L, ''single'', %L)::text', cl, D + 4));
  r := r || pg_temp.ok('TC-07 full class returns full=true (' || s || ')', s::jsonb ->> 'full' = 'true');
  s := pg_temp.as_(M[2], format('select public.waitlist_join(%L, %L)::text', cl, D + 4));
  r := r || pg_temp.ok('TC-07 waitlist entry created, position 1 (' || s || ')', s::jsonb ->> 'status' = 'waiting' and s::jsonb ->> 'position' = '1');
  r := r || pg_temp.ok('TC-07 no credit deducted (3 left) and no booking row',
    (select credits_left from public.memberships where member_id = M[2] and status = 'active') = 3
    and not exists (select 1 from public.bookings where member_id = M[2] and class_id = cl));
  s := pg_temp.as_(M[2], format('select public.waitlist_join(%L, %L)::text', cl, D + 4));
  r := r || pg_temp.ok('TC-07 joining twice refused', s like 'ERROR:%Already on the waitlist%');

  -- ===== TC-08 pack with 0 credits (expired) =====
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[4], p1));
  update public.memberships set credits_left = 0, status = 'expired' where member_id = M[4];
  s := pg_temp.as_(M[4], format('select public.request_booking(%L, ''single'', %L)::text', c2, D + 5));
  r := r || pg_temp.ok('TC-08 member with 0 credits refused (' || s || ')', s like 'ERROR:%No active membership%');
  s := pg_temp.as_(M[4], format('select public.waitlist_join(%L, %L)::text', cl, D + 4));
  r := r || pg_temp.ok('TC-08 waitlist also refused for 0 credits', s like 'ERROR:%No active membership%');

  -- ===== TC-20 cancellation window boundary (cut-off = class date minus N days at a set time; minute precision) =====
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('TCX Window', H, D + 1, '18:00', '19:00', 5) returning id into c;
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[5], unl));
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[6], unl));
  insert into public.bookings (class_id, member_id, booking_type, session_date, status) values
    (c, M[5], 'single', D + 1, 'approved'), (c, M[6], 'single', D + 1, 'approved');
  update public.settings set cancel_days_before = 1, cancel_cutoff_time = (now() at time zone 'Europe/Istanbul')::time + interval '1 minute';
  s := pg_temp.as_(M[5], format('select public.submit_cancellation_request(%L, %L, ''window plus one minute'')::text', c, D + 1));
  r := r || pg_temp.ok('TC-20 request 1 minute before the cut-off is free (deadline_passed false) (' || left(s, 50) || ')',
    (select deadline_passed from public.cancellation_requests where member_id = M[5] and class_id = c) is false);
  s := pg_temp.as_(A, format('select 1::text from (select public.decide_cancellation_request(%L, true, null, false)) q', (select id from public.cancellation_requests where member_id = M[5] and class_id = c)));
  r := r || pg_temp.ok('TC-20 free cancellation approved, booking cancelled, no penalty (' || s || ')',
    (select status from public.bookings where member_id = M[5] and class_id = c) = 'cancelled'
    and not exists (select 1 from public.penalties where member_id = M[5] and class_id = c));
  update public.settings set cancel_cutoff_time = (now() at time zone 'Europe/Istanbul')::time - interval '1 minute';
  s := pg_temp.as_(M[6], format('select public.submit_cancellation_request(%L, %L, ''window minus one minute'')::text', c, D + 1));
  r := r || pg_temp.ok('TC-20 request 1 minute after the cut-off is late (deadline_passed true) (' || left(s, 50) || ')',
    (select deadline_passed from public.cancellation_requests where member_id = M[6] and class_id = c) is true);
  s := pg_temp.as_(A, format('select 1::text from (select public.decide_cancellation_request(%L, true, null, true)) q', (select id from public.cancellation_requests where member_id = M[6] and class_id = c)));
  r := r || pg_temp.ok('TC-20 late cancellation approved with penalty late_cancellation (' || s || ')',
    exists (select 1 from public.penalties where member_id = M[6] and class_id = c and penalty_type = 'late_cancellation' and points > 0));
  update public.settings set cancel_days_before = 1, cancel_cutoff_time = '20:00';

  -- ===== TC-29 radius boundary, TC-30 code normalisation (live session starting in 3 minutes) =====
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity, active)
    values ('TCX Live', H, D, now_time + interval '3 minutes', case when now_time + interval '25 minutes' > now_time then now_time + interval '25 minutes' else time '23:59:59' end, 10, true) returning id into cl;
  for v_n in 7..10 loop
    s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[v_n], unl));
  end loop;
  select qr_settings.code into qr_code from public.qr_settings;
  update public.settings set location_check = true, facility_latitude = 41.0, facility_longitude = 29.0, location_radius_m = 150, location_accuracy_m = 200;
  r := r || pg_temp.ok('TC-29 test point 1 is 149 m away (' || round(public.distance_meters(41.0 + 149 / 111195.0, 29.0, 41.0, 29.0)::numeric, 2) || ' m)',
    abs(public.distance_meters(41.0 + 149 / 111195.0, 29.0, 41.0, 29.0) - 149) < 1);
  r := r || pg_temp.ok('TC-29 test point 2 is 151 m away (' || round(public.distance_meters(41.0 + 151 / 111195.0, 29.0, 41.0, 29.0)::numeric, 2) || ' m)',
    abs(public.distance_meters(41.0 + 151 / 111195.0, 29.0, 41.0, 29.0) - 151) < 1);
  s := pg_temp.as_(M[7], format('select public.check_in(%L, %s, 29.0, 10)::text', qr_code, (41.0 + 149 / 111195.0)::text));
  r := r || pg_temp.ok('TC-29 check-in at 149 m accepted (' || left(s, 80) || ')', s::jsonb ->> 'result' = 'ok');
  s := pg_temp.as_(M[8], format('select public.check_in(%L, %s, 29.0, 10)::text', qr_code, (41.0 + 151 / 111195.0)::text));
  r := r || pg_temp.ok('TC-29 check-in at 151 m rejected (' || left(s, 80) || ')', s::jsonb ->> 'result' = 'rejected'
    and not exists (select 1 from public.attendance where member_id = M[8] and class_id = cl));
  s := pg_temp.as_(A, 'update public.settings set location_radius_m = 19');
  r := r || pg_temp.ok('TC-29 radius 19 refused by setting (' || left(s, 70) || ')', s like 'ERROR:%location_radius_m%' or s like 'ERROR:%check constraint%');
  s := pg_temp.as_(A, 'update public.settings set location_radius_m = 5001');
  r := r || pg_temp.ok('TC-29 radius 5001 refused by setting (' || left(s, 70) || ')', s like 'ERROR:%location_radius_m%' or s like 'ERROR:%check constraint%');
  s := pg_temp.as_(A, 'update public.settings set location_radius_m = 20');
  r := r || pg_temp.ok('TC-29 radius 20 accepted (' || s || ')', s = '' and (select location_radius_m from public.settings) = 20);
  s := pg_temp.as_(A, 'update public.settings set location_radius_m = 5000');
  r := r || pg_temp.ok('TC-29 radius 5000 accepted (' || s || ')', s = '' and (select location_radius_m from public.settings) = 5000);
  update public.settings set location_check = false, location_radius_m = 150;
  s := pg_temp.as_(M[9], format('select public.check_in(%L)::text', ' ' || lower(substr(qr_code, 1, 3)) || ' ' || substr(qr_code, 4) || ' '));
  r := r || pg_temp.ok('TC-30 lower case code with spaces accepted (' || left(s, 80) || ')', s::jsonb ->> 'result' = 'ok');
  r := r || pg_temp.ok('TC-30 attendance row stored for the normalised code',
    exists (select 1 from public.attendance where member_id = M[9] and class_id = cl and source = 'qr'));
  update public.classes set active = false where id = cl;

  -- ===== TC-34 assign 8-Class Pack with cash payment =====
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, 1200, ''cash'')::text', M[11], pack));
  m_id := s::uuid;
  r := r || pg_temp.ok('TC-34 membership active, credits 8, end date = start + 59 (60-day period, start day counted)',
    (select status = 'active' and credits_left = 8 and end_date = start_date + 59 from public.memberships where id = m_id));
  r := r || pg_temp.ok('TC-34 payment row 1200 cash recorded by the administrator',
    exists (select 1 from public.payments where membership_id = m_id and amount = 1200 and method = 'cash' and recorded_by = A));
  r := r || pg_temp.ok('TC-34 member notified (membership_assigned)',
    exists (select 1 from public.notifications where recipient_id = M[11] and type = 'membership_assigned'));
  s := pg_temp.as_(M[12], format('select public.membership_assign(%L, %L, null, null, null)::text', M[12], pack));
  r := r || pg_temp.ok('TC-34 member cannot assign a membership to self', s like 'ERROR:%Admin only%');

  -- ===== TC-36 freeze boundaries =====
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[13], pack));
  m_id := s::uuid;
  s := pg_temp.as_(A, format('select 1::text from (select public.membership_freeze(%L, %L, %L)) q', m_id, D + 1, D + 14));
  r := r || pg_temp.ok('TC-36 14-day freeze accepted (' || s || ')', s = '1');
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[14], pack));
  m_id2 := s::uuid;
  s := pg_temp.as_(A, format('select 1::text from (select public.membership_freeze(%L, %L, %L)) q', m_id2, D + 1, D + 15));
  r := r || pg_temp.ok('TC-36 15-day freeze refused (' || s || ')', s like 'ERROR:%Invalid freeze dates%');
  s := pg_temp.as_(A, format('select 1::text from (select public.membership_freeze(%L, %L, %L)) q', m_id2, D + 3, D + 2));
  r := r || pg_temp.ok('TC-36 0-day freeze refused (' || s || ')', s like 'ERROR:%Invalid freeze dates%');
  r := r || pg_temp.ok('TC-36 refused freezes leave the membership unchanged',
    (select frozen_from is null and status = 'active' and end_date = start_date + 59 from public.memberships where id = m_id2));
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[15], unl));
  s := pg_temp.as_(A, format('select 1::text from (select public.membership_freeze(%L, %L, %L)) q', s::uuid, D + 1, D + 1));
  r := r || pg_temp.ok('TC-36 1-day freeze on the unlimited plan (max 0) refused (' || s || ')', s like 'ERROR:%Invalid freeze dates%');

  -- ===== TC-37 unfreeze early =====
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[16], pack));
  m_id := s::uuid;
  select end_date into before_end from public.memberships where id = m_id;
  s := pg_temp.as_(A, format('select 1::text from (select public.membership_freeze(%L, %L, %L)) q', m_id, D, D + 2));
  r := r || pg_temp.ok('TC-37 3-day freeze starting today: state frozen, end date + 3',
    (select status = 'frozen' and end_date = before_end + 3 from public.memberships where id = m_id));
  s := pg_temp.as_(A, format('select 1::text from (select public.membership_unfreeze(%L)) q', m_id));
  r := r || pg_temp.ok('TC-37 early unfreeze: state active, end date restored, freeze dates cleared (' || s || ')',
    (select status = 'active' and end_date = before_end and frozen_from is null and frozen_until is null from public.memberships where id = m_id));
  r := r || pg_temp.ok('TC-37 member notified (membership_unfrozen)',
    exists (select 1 from public.notifications where recipient_id = M[16] and type = 'membership_unfrozen'));

  -- ===== TC-38 cancel membership, booking refused; TC-41 invalid freeze/unfreeze =====
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[17], pack));
  m_id := s::uuid;
  s := pg_temp.as_(A, format('select 1::text from (select public.membership_cancel(%L)) q', m_id));
  r := r || pg_temp.ok('TC-38 membership cancelled (' || s || ')', (select status from public.memberships where id = m_id) = 'cancelled');
  s := pg_temp.as_(M[17], format('select public.request_booking(%L, ''single'', %L)::text', c2, D + 5));
  r := r || pg_temp.ok('TC-38 booking attempt after cancellation refused (' || s || ')', s like 'ERROR:%No active membership%');
  s := pg_temp.as_(A, format('select 1::text from (select public.membership_freeze(%L, %L, %L)) q', m_id, D + 1, D + 3));
  r := r || pg_temp.ok('TC-41 freezing a cancelled membership refused (' || s || ')', s like 'ERROR:%Active membership not found%');
  s := pg_temp.as_(A, format('select 1::text from (select public.membership_freeze(%L, %L, %L)) q',
    (select id from public.memberships where member_id = M[4]), D + 1, D + 3));
  r := r || pg_temp.ok('TC-41 freezing an expired membership refused (' || s || ')', s like 'ERROR:%Active membership not found%');
  s := pg_temp.as_(A, format('select 1::text from (select public.membership_unfreeze(%L)) q', (select id from public.memberships where member_id = M[11])));
  r := r || pg_temp.ok('TC-41 unfreezing an active membership without a freeze refused (' || s || ')', s like 'ERROR:%Scheduled freeze not found%');
  r := r || pg_temp.ok('TC-41 states unchanged (cancelled, expired, active)',
    (select status from public.memberships where member_id = M[17]) = 'cancelled'
    and (select status from public.memberships where member_id = M[4]) = 'expired'
    and (select status from public.memberships where member_id = M[11]) = 'active');

  -- ===== TC-53 dashboard KPIs equal SQL counts =====
  v_stats := pg_temp.as_(A, 'select public.dashboard_stats()::text')::jsonb;
  r := r || pg_temp.ok('TC-53 active_members = SQL count (' || (v_stats ->> 'active_members') || ')',
    (v_stats ->> 'active_members')::int = (select count(*) from public.memberships where status = 'active' and D between start_date and end_date));
  r := r || pg_temp.ok('TC-53 frozen = SQL count (' || (v_stats ->> 'frozen') || ')',
    (v_stats ->> 'frozen')::int = (select count(*) from public.memberships where status = 'frozen'));
  r := r || pg_temp.ok('TC-53 expiring_7d = SQL count (' || (v_stats ->> 'expiring_7d') || ')',
    (v_stats ->> 'expiring_7d')::int = (select count(*) from public.memberships where status in ('active', 'frozen') and end_date >= D and end_date <= D + 7));
  r := r || pg_temp.ok('TC-53 checkins_today = SQL count (' || (v_stats ->> 'checkins_today') || ')',
    (v_stats ->> 'checkins_today')::int = (select count(*) from public.attendance where session_date = D));
  r := r || pg_temp.ok('TC-53 waitlist_count = SQL count (' || (v_stats ->> 'waitlist_count') || ')',
    (v_stats ->> 'waitlist_count')::int = (select count(*) from public.waitlist where status = 'waiting'));
  r := r || pg_temp.ok('TC-53 revenue_this_month = SQL sum (' || (v_stats ->> 'revenue_this_month') || ')',
    (v_stats ->> 'revenue_this_month')::numeric = (select coalesce(sum(amount), 0) from public.payments
      where (paid_at at time zone 'Europe/Istanbul')::date >= date_trunc('month', D)::date and (paid_at at time zone 'Europe/Istanbul')::date < (date_trunc('month', D) + interval '1 month')::date));
  s := pg_temp.as_(A, format('select public.payment_record(%L, 321, ''card'', ''kpi'')::text', (select id from public.memberships where member_id = M[11])));
  update public.memberships set end_date = D + 7 where member_id = M[13];
  insert into public.waitlist (class_id, session_date, member_id, position) values (cl, D, M[18], 1);
  v_stats2 := pg_temp.as_(A, 'select public.dashboard_stats()::text')::jsonb;
  r := r || pg_temp.ok('TC-53 revenue rose by exactly 321', (v_stats2 ->> 'revenue_this_month')::numeric - (v_stats ->> 'revenue_this_month')::numeric = 321);
  r := r || pg_temp.ok('TC-53 waitlist_count rose by exactly 1', (v_stats2 ->> 'waitlist_count')::int - (v_stats ->> 'waitlist_count')::int = 1);
  r := r || pg_temp.ok('TC-53 expiring_7d rose by the one membership set to end in 7 days', (v_stats2 ->> 'expiring_7d')::int - (v_stats ->> 'expiring_7d')::int = 1);
  s := pg_temp.as_(M[1], 'select public.dashboard_stats()::text');
  r := r || pg_temp.ok('TC-53 members cannot read the dashboard KPIs', s like 'ERROR:%Admin only%');

  -- ===== TC-54 facility type and name =====
  s := pg_temp.as_(A, 'update public.settings set facility_type = ''campus_club'', facility_name = ''Test Club (unchanged)''');
  r := r || pg_temp.ok('TC-54 admin saves campus_club / Test Club (unchanged) (' || s || ')', s = '' and (select facility_type || '/' || facility_name from public.settings) = 'campus_club/Test Club (unchanged)');
  s := pg_temp.as_anon('select facility_type || ''/'' || facility_name from public.settings');
  r := r || pg_temp.ok('TC-54 anonymous sign-in page reads the new brand (' || s || ')', s = 'campus_club/Test Club (unchanged)');
  s := pg_temp.as_(H, 'with u as (update public.settings set facility_name = ''Hack'' returning 1) select count(*)::text from u');
  r := r || pg_temp.ok('TC-54 instructor cannot change facility settings (' || left(s, 60) || ')', s like 'ERROR:%' or s = '0');
  update public.settings set facility_type = 'studio', facility_name = 'FlexPass';

  -- ===== TC-56 plan create / edit / deactivate =====
  s := pg_temp.as_(A, $q$select public.plan_save(null, 'TCX Plan', 'pack', 30, 10, 800, 7, true, 905)::text$q$);
  pn := s::uuid;
  r := r || pg_temp.ok('TC-56 plan created with the entered values',
    exists (select 1 from public.membership_plans where id = pn and kind = 'pack' and duration_days = 30 and credits = 10 and price = 800 and max_freeze_days = 7 and active));
  s := pg_temp.as_(A, format('select public.plan_save(%L, ''TCX Plan'', ''pack'', 30, 10, 900, 7, true, 905)::text', pn));
  r := r || pg_temp.ok('TC-56 price edited to 900', (select price from public.membership_plans where id = pn) = 900);
  s := pg_temp.as_(M[19], format('select count(*)::text from public.membership_plans where id = %L', pn));
  r := r || pg_temp.ok('TC-56 active plan visible to members', s = '1');
  s := pg_temp.as_(A, format('select public.plan_save(%L, ''TCX Plan'', ''pack'', 30, 10, 900, 7, false, 905)::text', pn));
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[19], pn));
  r := r || pg_temp.ok('TC-56 deactivated plan cannot be assigned (' || s || ')', s like 'ERROR:%Active plan not found%');
  s := pg_temp.as_(M[19], format('select count(*)::text from public.membership_plans where id = %L', pn));
  r := r || pg_temp.ok('TC-56 deactivated plan hidden from members', s = '0');
  s := pg_temp.as_(M[19], $q$select public.plan_save(null, 'X', 'pack', 30, 10, 1, 7, true, 1)::text$q$);
  r := r || pg_temp.ok('TC-56 member cannot create plans', s like 'ERROR:%Admin only%');

  -- ===== TC-58 class types and penalty types =====
  s := pg_temp.as_(A, $q$insert into public.class_types (name, emoji, color, sort) values ('TCX Type', 'x', '#112233', 500) returning id::text$q$);
  r := r || pg_temp.ok('TC-58 admin adds a class type (' || left(s, 40) || ')', s ~ '^[0-9a-f-]{36}$');
  r := r || pg_temp.ok('TC-58 new class type is listed for the class form (active types read by an instructor)',
    pg_temp.as_(H, $q$select count(*)::text from public.class_types where name = 'TCX Type' and active$q$) = '1');
  s := pg_temp.as_(H, $q$insert into public.class_types (name) values ('TCX Instructor Type') returning id::text$q$);
  r := r || pg_temp.ok('TC-58 instructor cannot add class types (administrator-only by design) (' || left(s, 60) || ')', s like 'ERROR:%row-level security%');
  s := pg_temp.as_(A, $q$update public.class_types set active = false where name = 'TCX Type'$q$);
  r := r || pg_temp.ok('TC-58 class type removed from the form by deactivation',
    pg_temp.as_(H, $q$select count(*)::text from public.class_types where name = 'TCX Type' and active$q$) = '0');
  s := pg_temp.as_(H, $q$select public.add_penalty_type('TCX Penalty', 3, null)$q$);
  r := r || pg_temp.ok('TC-58 instructor adds a penalty type (' || s || ')', s like 'custom_%');
  r := r || pg_temp.ok('TC-58 new penalty type usable in the penalty form',
    (select count(*) from public.penalty_types where code = s and active and not automatic) = 1
    and pg_temp.as_(H, format('select public.add_penalties(array[%L]::uuid[], %L, %L, ''x'')::text', M[20], s, D)) = '1');
  perform pg_temp.as_(H, format('select 1::text from (select public.update_penalty_type(%L, ''TCX Penalty'', 3, null, false)) q', s));
  r := r || pg_temp.ok('TC-58 removed (deactivated) penalty type cannot be used again',
    pg_temp.as_(H, format('select public.add_penalties(array[%L]::uuid[], %L, %L, ''x'')::text', M[20], s, D)) like 'ERROR:%Invalid penalty type%');
  s := pg_temp.as_(M[20], $q$select public.add_penalty_type('TCX Member', 3, null)$q$);
  r := r || pg_temp.ok('TC-58 member cannot add penalty types (' || left(s, 60) || ')', s like 'ERROR:%access is required%');

  -- ===== TC-60 attendance list, manual mark, own history =====
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity, active)
    values ('TCX Past', H, D, '00:01', '00:02', 10, true) returning id into c;
  insert into public.bookings (class_id, member_id, booking_type, session_date, status) values
    (c, M[21], 'single', D, 'approved'), (c, M[22], 'single', D, 'approved');
  insert into public.attendance (class_id, session_date, member_id, source) values (c, D, M[21], 'qr');
  s := pg_temp.as_(H, format('select count(*)::text from public.session_participants(%L, %L)', c, D));
  r := r || pg_temp.ok('TC-60 instructor sees the attendance list (2 booked) (' || left(s, 60) || ')', s = '2');
  s := pg_temp.as_(H, format('insert into public.attendance (class_id, session_date, member_id) values (%L, %L, %L)', c, D, M[22]));
  r := r || pg_temp.ok('TC-60 instructor cannot mark attendance by hand (administrator-only) (' || left(s, 60) || ')', s like 'ERROR:%row-level security%');
  s := pg_temp.as_(A, format('insert into public.attendance (class_id, session_date, member_id) values (%L, %L, %L)', c, D, M[22]));
  r := r || pg_temp.ok('TC-60 administrator marks M22 present (' || s || ')',
    (select source from public.attendance where class_id = c and member_id = M[22]) = 'manual');
  s := pg_temp.as_(M[22], 'select count(*)::text from public.attendance');
  r := r || pg_temp.ok('TC-60 member sees only own attendance rows (' || s || ')', s = '1');
  s := pg_temp.as_(M[22], 'select count(*)::text from public.my_attendance()');
  r := r || pg_temp.ok('TC-60 attendance history lists the manual mark (' || s || ')', s = '1');
  s := pg_temp.as_(M[21], format('select count(*)::text from public.attendance where member_id = %L', M[22]));
  r := r || pg_temp.ok('TC-60 member cannot read another member''s attendance', s = '0');

  -- ===== TC-62 booking horizon: 2 months ahead =====
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('TCX Far', H, D + 62, '12:00', '13:00', 5) returning id into c;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('TCX Far', H, D + 63, '12:00', '13:00', 5) returning id into c2;
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[23], unl));
  update public.memberships set end_date = D + 90 where member_id = M[23];
  s := pg_temp.as_(M[23], format('select public.request_booking(%L, ''single'', %L)::text', c, D + 62));
  r := r || pg_temp.ok('TC-62 class 62 days ahead can be booked (' || left(s, 60) || ')', s::jsonb ->> 'full' = 'false');
  s := pg_temp.as_(M[23], format('select public.request_booking(%L, ''single'', %L)::text', c2, D + 63));
  r := r || pg_temp.ok('TC-62 class 63 days ahead refused (' || s || ')', s like 'ERROR:%Invalid session date%');

  -- ===== TC-63 My Membership data equals the database =====
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, 600, ''cash'')::text', M[24], pack));
  m_id := s::uuid;
  s := pg_temp.as_(A, format('select public.payment_record(%L, 300, ''card'', ''second'')::text', m_id));
  update public.memberships set credits_left = 5 where id = m_id;
  v_json := pg_temp.as_(M[24], 'select public.my_membership()::text')::jsonb;
  r := r || pg_temp.ok('TC-63 plan name and kind match the database', v_json -> 'plan' ->> 'name' = '8-Class Pack' and v_json -> 'plan' ->> 'kind' = 'pack');
  r := r || pg_temp.ok('TC-63 credits left = 5 and end date match',
    (v_json -> 'membership' ->> 'credits_left')::int = 5
    and (v_json -> 'membership' ->> 'end_date')::date = (select end_date from public.memberships where id = m_id));
  r := r || pg_temp.ok('TC-63 two payments listed, sum equals the payments table (900)',
    jsonb_array_length(v_json -> 'recent_payments') = 2
    and (select sum((x ->> 'amount')::numeric) from jsonb_array_elements(v_json -> 'recent_payments') x) = (select sum(amount) from public.payments where membership_id = m_id)
    and (select sum(amount) from public.payments where membership_id = m_id) = 900);

  -- ===== TC-64 booking statuses visible to the member =====
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('TCX S1', H, D + 6, '12:00', '13:00', 1) returning id into c;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('TCX S2', H, D + 7, '12:00', '13:00', 5) returning id into c2;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('TCX S3', H, D + 8, '12:00', '13:00', 5) returning id into c3;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('TCX S4', H, D + 9, '12:00', '13:00', 5) returning id into c4;
  insert into public.bookings (class_id, member_id, booking_type, session_date, status) values
    (c2, M[24], 'single', D + 7, 'pending'), (c, M[24], 'single', D + 6, 'approved'),
    (c3, M[24], 'single', D + 8, 'rejected'), (c4, M[24], 'single', D + 9, 'cancelled');
  insert into public.waitlist (class_id, session_date, member_id, position) values (c3, D + 8, M[24], 1);
  s := pg_temp.as_(M[24], $q$select string_agg(status, ',' order by status) from public.bookings$q$);
  r := r || pg_temp.ok('TC-64 member reads own approved / cancelled / pending / rejected bookings (' || s || ')', s = 'approved,cancelled,pending,rejected');
  s := pg_temp.as_(M[24], $q$select status from public.waitlist$q$);
  r := r || pg_temp.ok('TC-64 member reads the waitlist status (' || s || ')', s = 'waiting');

  -- ===== TC-73 profile column protection =====
  s := pg_temp.as_(M[1], format('update public.profiles set role = ''admin'' where id = %L', M[1]));
  r := r || pg_temp.ok('TC-73 member cannot set own role to admin (' || left(s, 60) || ')', s like 'ERROR:%permission denied%');
  s := pg_temp.as_(M[1], format('update public.profiles set phone = ''5550000000'' where id = %L', M[1]));
  r := r || pg_temp.ok('TC-73 member cannot set own phone through the API (' || left(s, 60) || ')', s like 'ERROR:%permission denied%');
  r := r || pg_temp.ok('TC-73 role and phone unchanged', (select role = 'member' and phone is null from public.profiles where id = M[1]));
  s := pg_temp.as_(M[1], format('update public.profiles set about = ''hello'' where id = %L', M[1]));
  r := r || pg_temp.ok('TC-73 control: allowed column (profile text) is writable (' || s || ')', s = '' and (select about from public.profiles where id = M[1]) = 'hello');

  -- ===== TC-74 RLS on every public table =====
  select count(*) into v_n from pg_tables where schemaname = 'public' and not rowsecurity;
  r := r || pg_temp.ok('TC-74 public tables without row level security: ' || v_n, v_n = 0);
  select count(*) into v_n from pg_tables where schemaname = 'public';
  r := r || pg_temp.ok('TC-74 public tables checked: ' || v_n, v_n > 0);

  -- ===== TC-40 daily job: reminder once, due freeze ended (runs last: it changes fixture states) =====
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[18], pack));
  m_id := s::uuid;
  update public.memberships set end_date = D + 7 where id = m_id;
  s := pg_temp.as_(A, format('select public.membership_assign(%L, %L, null, null, null)::text', M[10], pack));
  m_id2 := s::uuid;
  update public.memberships set status = 'frozen', frozen_from = D - 4, frozen_until = D - 1 where id = m_id2;
  perform set_config('request.jwt.claims', '', true);
  perform public.memberships_daily();
  perform public.memberships_daily();
  r := r || pg_temp.ok('TC-40 exactly one reminder for the membership ending in 7 days after two runs',
    (select count(*) from public.notifications where recipient_id = M[18] and type = 'membership_expiring') = 1);
  r := r || pg_temp.ok('TC-40 due freeze ended: state active, freeze dates cleared',
    (select status = 'active' and frozen_from is null and frozen_until is null from public.memberships where id = m_id2));
  r := r || pg_temp.ok('TC-40 member notified that the freeze ended',
    exists (select 1 from public.notifications where recipient_id = M[10] and type = 'membership_unfrozen'));

  raise exception E'RESULT: % checks, % passed. NOT PASSED:\n%',
    cardinality(r),
    (select count(*) from unnest(r) x where x like 'PASS%'),
    coalesce((select string_agg(x, E'\n') from unnest(r) x where x not like 'PASS%'), 'none') || E'\n--- ALL ---\n' || array_to_string(r, E'\n');
end $t$;
