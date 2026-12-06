-- Stage 3 test: QR attendance, location, and penalty points. It raises an error at the end to roll back changes.
-- Run: supabase db query --remote --yes -f supabase/tests/stage3_attendance.sql
-- Results appear in the error message ("RESULT: N tests, N passed"). Classes are scheduled relative to now;
-- do not run near midnight (before 00:30 or after 22:30).

create function pg_temp.assert_true(p_condition boolean, p_message text) returns boolean
language plpgsql as $f$
begin
  if p_condition is not true then raise exception 'UNEXPECTED: %', p_message; end if;
  return true;
end $f$;

create function pg_temp.run_case(p_name text, p_user uuid, p_query text, p_expected text default null) returns text
language plpgsql as $f$
declare
  v_error text;
  v_role text := current_user;
  v_passed boolean;
begin
  begin
    if p_user is not null then
      perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
      perform set_config('role', 'authenticated', true);
    end if;
    execute p_query;
    perform set_config('role', v_role, true);
  exception when others then
    v_error := sqlerrm;
  end;
  v_passed := case when p_expected is null then v_error is null else coalesce(v_error ilike '%' || p_expected || '%', false) end;
  return (case when v_passed then 'PASSED ' else '*** FAILED *** ' end) || p_name || coalesce(' → ' || v_error, '');
end $f$;

do $t$
declare
  A  uuid := 'bbbbbbbb-0000-4000-8000-000000000001';  -- admin
  H  uuid := 'bbbbbbbb-0000-4000-8000-000000000002';  -- instructor
  U1 uuid := 'bbbbbbbb-0000-4000-8000-000000000003';
  U2 uuid := 'bbbbbbbb-0000-4000-8000-000000000004';
  U3 uuid := 'bbbbbbbb-0000-4000-8000-000000000005';
  U4 uuid := 'bbbbbbbb-0000-4000-8000-000000000006';
  U5 uuid := 'bbbbbbbb-0000-4000-8000-000000000007';
  U6 uuid := 'bbbbbbbb-0000-4000-8000-000000000008';
  Z  uuid := 'bbbbbbbb-0000-4000-8000-000000000009';  -- has not changed password
  D date := (now() at time zone 'Europe/Istanbul')::date;
  now_time time := (now() at time zone 'Europe/Istanbul')::time;
  r text[] := '{}';
  code text;
  T1 uuid; T2 uuid; T3 uuid; T4 uuid;
  T5 uuid;
  bk_u2_t4 uuid;
begin
  if now_time < '00:30' or now_time > '22:30' then
    raise exception 'Test cannot run near midnight (time: %).', now_time;
  end if;

  insert into auth.users (id, email, aud, role)
  select x, 'test3_' || right(x::text, 2) || '@members.flexpass', 'authenticated', 'authenticated'
  from unnest(array[A, H, U1, U2, U3, U4, U5, U6, Z]) x;
  insert into public.profiles (id, username, full_name, role, must_change_password) values
    (A, 'test3_a', 'Test Admin', 'admin', false),
    (H, 'test3_h', 'Test Instructor', 'instructor', false),
    (U1, 'test3_u1', 'Test Member 1', 'member', false),
    (U2, 'test3_u2', 'Test Member 2', 'member', false),
    (U3, 'test3_u3', 'Test Member 3', 'member', false),
    (U4, 'test3_u4', 'Test Member 4', 'member', false),
    (U5, 'test3_u5', 'Test Member 5', 'member', false),
    (U6, 'test3_u6', 'Test Member 6', 'member', false),
    (Z, 'test3_z', 'Test Z', 'member', true);

  update public.settings set checkin_opens_min_before = 30, on_time_min_before = 5, checkin_closes_min_after = 10,
    location_check = false, penalties_start_at = now() - interval '2 days';
  select qr_settings.code into code from public.qr_settings;
  -- Check-in requires an active membership: admin assigns Monthly Unlimited to every test member.
  update public.profiles set privacy_consent_at = now(), location_consent = true where id in (U1, U2, U3, U4, U5, U6);
  r := r || pg_temp.run_case('00 memberships are assigned', A, (
    select string_agg(format('select public.membership_assign(%L, (select id from public.membership_plans where name = ''Monthly Unlimited''), null, null, null)', u), '; ')
    from unnest(array[U1, U2, U3, U4, U5, U6]) u));

  -- Single-session classes today: T1 starts in 10 min (on time), T2 started 7 min ago (late), T3 started 12 min ago (closed), T4 started 20 min ago,
  -- T5 starts in 2 min (last minute).
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity, active)
    values ('Training', H, D, now_time + interval '10 minutes', now_time + interval '40 minutes', 4, true) returning id into T1;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity, active)
    values ('Technique', H, D, now_time - interval '7 minutes', now_time + interval '23 minutes', 4, false) returning id into T2;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity, active)
    values ('Basics', H, D, now_time - interval '12 minutes', now_time + interval '18 minutes', 4, false) returning id into T3;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity, active)
    values ('Trial', H, D, now_time - interval '20 minutes', now_time + interval '10 minutes', 4, false) returning id into T4;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity, active)
    values ('Training', H, D, now_time + interval '2 minutes', now_time + interval '32 minutes', 4, false) returning id into T5;

  -- Bookings are inserted directly as approved.
  insert into public.bookings (class_id, member_id, booking_type, session_date, status, decided_at) values
    (T1, U1, 'single', D, 'approved', now()),
    (T1, U4, 'single', D, 'approved', now()),
    (T2, U5, 'single', D, 'approved', now()),
    (T3, U6, 'single', D, 'approved', now()),
    (T4, U1, 'single', D, 'approved', now()),
    (T4, U6, 'single', D, 'approved', now()),
    (T5, U3, 'single', D, 'approved', now());
  -- U2 has a weekly booking for T4 but skipped today with a cannot-attend notice.
  insert into public.bookings (class_id, member_id, booking_type, start_date, status, decided_at)
    values (T4, U2, 'weekly', D, 'approved', now()) returning id into bk_u2_t4;
  insert into public.booking_exceptions (booking_id, session_date) values (bk_u2_t4, D);
  -- U4 cancelled T4 before the session; administrator removed U3 after it. Neither gets a penalty.
  insert into public.bookings (class_id, member_id, booking_type, session_date, status, decided_at, cancelled_by, cancelled_at) values
    (T4, U4, 'single', D, 'cancelled', now() - interval '3 hours', U4, now() - interval '2 hours'),
    (T4, U3, 'single', D, 'cancelled', now() - interval '3 hours', A, now() - interval '1 minute');

  -- ===== PHASE 1: only T1 is open (on-time window) =====
  update public.classes set active = true where id = T1;
  r := r || pg_temp.run_case('Y1 booked member checks in on time', U1,
    format('select pg_temp.assert_true((public.check_in(%L))->>''status'' = ''on_time'', ''on time'')', code));
  r := r || pg_temp.run_case('Y2 second check-in for same session reports already checked in', U1,
    format('select pg_temp.assert_true((public.check_in(%L))->>''result'' = ''already'', ''already'')', code));
  r := r || pg_temp.run_case('Y3 incorrect code is rejected', U2,
    'select pg_temp.assert_true((public.check_in(''ABCDEF''))->>''result'' = ''rejected'', ''invalid code'')');
  r := r || pg_temp.run_case('Y4 unbooked member checks in as walk-in without penalty', U3,
    format('select pg_temp.assert_true((public.check_in(%L))->>''status'' = ''walk_in'', ''walk-in'')', code));
  r := r || pg_temp.run_case('Y5 lowercase code with spaces is accepted', U4,
    format('select pg_temp.assert_true((public.check_in(%L))->>''status'' = ''on_time'', ''lowercase'')', ' ' || lower(substr(code, 1, 3)) || ' ' || substr(code, 4) || ' '));
  r := r || pg_temp.run_case('Y6 instructor cannot check in', H, format('select public.check_in(%L)', code), 'Members only');
  r := r || pg_temp.run_case('Y7 member who has not changed password cannot check in', Z, format('select public.check_in(%L)', code), 'Change your password');
  r := r || pg_temp.run_case('Y8 on-time attendance has no penalty', null,
    format('select pg_temp.assert_true((select count(*) from public.penalties where member_id in (%L, %L, %L) and class_id = %L) = 0, ''penalty'')', U1, U3, U4, T1));
  r := r || pg_temp.run_case('Y9 attendance row records QR source', null,
    format('select pg_temp.assert_true((select source from public.attendance where member_id = %L and class_id = %L) = ''qr'', ''source'')', U1, T1));

  -- ===== PHASE 2: only T2 is open (late window) =====
  update public.classes set active = false where id = T1;
  update public.classes set active = true where id = T2;
  r := r || pg_temp.run_case('G1 late attendee checks in with 2 points', U5,
    format('select pg_temp.assert_true((public.check_in(%L))->>''status'' = ''late'', ''late'')', code));
  r := r || pg_temp.run_case('G2 late penalty has 2 active points', null,
    format('select pg_temp.assert_true((select points from public.penalties where member_id = %L and class_id = %L and penalty_type = ''late'' and status = ''active'') = 2, ''late points'')', U5, T2));
  r := r || pg_temp.run_case('G3 member sees own total of 2', U5,
    'select pg_temp.assert_true(public.my_penalty_total() = 2, ''total'')');

  -- ===== PHASE 2b: only T5 is open (within 5 minutes of start: last-minute, 1 point) =====
  update public.classes set active = false where id = T2;
  update public.classes set active = true where id = T5;
  r := r || pg_temp.run_case('G4 last-minute attendee checks in', U3,
    format('select pg_temp.assert_true((public.check_in(%L))->>''status'' = ''last_minute'', ''last minute'')', code));
  r := r || pg_temp.run_case('G5 last-minute penalty has 1 point and sanction', null,
    format('select pg_temp.assert_true((select points from public.penalties where member_id = %L and class_id = %L and penalty_type = ''last_minute'' and sanction is null) = 1, ''last minute points'')', U3, T5));
  update public.classes set active = false where id = T5;

  -- ===== PHASE 3: T3 is the only class but its window is closed (12 min > 10 min) =====
  update public.classes set active = true where id = T3;
  r := r || pg_temp.run_case('C1 check-in after window closes is rejected', U6,
    format('select pg_temp.assert_true((public.check_in(%L))->>''result'' = ''rejected'', ''closed'')', code));

  -- ===== PHASE 4: no-shows (T3: U6; T4: U1 and U6; U2 skipped, U4 cancelled, U3 was removed) =====
  update public.classes set active = true where id in (T3, T4);
  r := r || pg_temp.run_case('X1 no-shows are processed', null, 'select public.process_no_shows()');
  r := r || pg_temp.run_case('X2 U1 gets 5-point no-show penalty for T4', null,
    format('select pg_temp.assert_true((select points from public.penalties where member_id = %L and class_id = %L and penalty_type = ''no_show'') = 5, ''U1'')', U1, T4));
  r := r || pg_temp.run_case('X3 U6 gets no-show penalties for T3 and T4, total 10', null,
    format('select pg_temp.assert_true((select coalesce(sum(points), 0) from public.penalties where member_id = %L and penalty_type = ''no_show'') = 10, ''U6'')', U6));
  r := r || pg_temp.run_case('X4 U2 cannot-attend notice prevents penalty', null,
    format('select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L) = 0, ''U2'')', U2));
  r := r || pg_temp.run_case('X5 U4 who cancelled earlier gets no no-show penalty', null,
    format('select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L and penalty_type = ''no_show'') = 0, ''U4'')', U4));
  r := r || pg_temp.run_case('X6 U3 removed by administrator after session gets no penalty', null,
    format('select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L and penalty_type = ''no_show'') = 0, ''U3'')', U3));
  r := r || pg_temp.run_case('X7 on-time U1 gets no no-show penalty for T1', null,
    format('select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L and class_id = %L) = 0, ''U1 T1'')', U1, T1));
  r := r || pg_temp.run_case('X8 rerunning process does not duplicate penalties', null,
    format('select public.process_no_shows(); select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L and penalty_type = ''no_show'') = 2, ''repeat'')', U6));
  r := r || pg_temp.run_case('X9 member received no-show notification', U1,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''penalty'') >= 1, ''notification'')');

  -- ===== PHASE 5: my attendance, excused, manual attendance =====
  r := r || pg_temp.run_case('M1 member sees own attendance including on-time and no-show', U1,
    'select pg_temp.assert_true((select count(*) from public.my_attendance() where status = ''on_time'') >= 1 and (select count(*) from public.my_attendance() where status = ''no_show'') >= 1, ''my attendance'')');
  r := r || pg_temp.run_case('M2 member cannot excuse another penalty', U1,
    format('select public.set_penalty_status((select id from public.penalties where member_id = %L and class_id = %L), false, ''x'')', U6, T3), 'Instructor or administrator access');
  r := r || pg_temp.run_case('M3 instructor excuses a penalty', H,
    format('select public.set_penalty_status((select id from public.penalties where member_id = %L and class_id = %L), false, ''exam'')', U6, T3));
  r := r || pg_temp.run_case('M4 U6 total falls to 5', U6,
    'select pg_temp.assert_true(public.my_penalty_total() = 5, ''U6 total'')');
  r := r || pg_temp.run_case('M5 excused penalty appears in list', U6,
    'select pg_temp.assert_true((select count(*) from public.my_attendance() where penalty_status = ''excused'' and excuse_note = ''exam'') = 1, ''excused'')');
  r := r || pg_temp.run_case('M6 administrator adds manual attendance and excuses U1 no-show penalty', A,
    format('insert into public.attendance (class_id, session_date, member_id) values (%L, %L, %L)', T4, D, U1));
  r := r || pg_temp.run_case('M7 U1 total is 0', U1,
    'select pg_temp.assert_true(public.my_penalty_total() = 0, ''U1 total'')');
  r := r || pg_temp.run_case('M8 deleting manual attendance restores penalty', null,
    format('delete from public.attendance where class_id = %L and member_id = %L and source = ''manual''; select pg_temp.assert_true((select status from public.penalties where member_id = %L and class_id = %L) = ''active'', ''restored'')', T4, U1, U1, T4));
  r := r || pg_temp.run_case('M9 instructor restores excused penalty', H,
    format('select public.set_penalty_status((select id from public.penalties where member_id = %L and class_id = %L), true)', U6, T3));

  -- ===== PHASE 6: staff views and permissions =====
  r := r || pg_temp.run_case('S1 instructor sees penalty summary for U6', H,
    format('select pg_temp.assert_true((select total from public.penalty_summary() where member_id = %L) = 10, ''summary'')', U6));
  r := r || pg_temp.run_case('S2 member cannot see penalty summary', U1, 'select * from public.penalty_summary()', 'Instructor or administrator access');
  r := r || pg_temp.run_case('S3 member cannot see another penalty in table', U1,
    format('select pg_temp.assert_true((select count(*) from public.penalties where member_id <> %L) = 0, ''another member penalty'')', U1));
  r := r || pg_temp.run_case('S4 instructor sees all penalties in table', H,
    'select pg_temp.assert_true((select count(*) from public.penalties) >= 4, ''instructor penalties'')');
  r := r || pg_temp.run_case('S5 instructor saves attendance settings', H, 'select public.save_attendance_settings(30, 5, 10)');
  r := r || pg_temp.run_case('S6 invalid settings rejected when early window exceeds opening window', H, 'select public.save_attendance_settings(30, 40, 10)', 'cannot exceed');
  r := r || pg_temp.run_case('S7 member cannot save attendance settings', U1, 'select public.save_attendance_settings(30, 5, 10)', 'Instructor or administrator access');
  r := r || pg_temp.run_case('S8 instructor cannot change location settings', H,
    'with u as (update public.settings set location_radius_m = 999 returning 1) select pg_temp.assert_true(count(*) = 0, ''instructor location'') from u');
  r := r || pg_temp.run_case('S9 administrator sees QR code', A,
    'select pg_temp.assert_true(length(public.get_qr_code()) = 6, ''code'')');
  r := r || pg_temp.run_case('S10 instructor cannot see QR code', H, 'select public.get_qr_code()', 'Administrator access');
  r := r || pg_temp.run_case('S11 member cannot read QR table', U1, 'select * from public.qr_settings', 'permission denied');
  r := r || pg_temp.run_case('S12 administrator creates new code and invalidates old code', A,
    'select pg_temp.assert_true(public.regenerate_qr_code() <> ' || quote_literal(code) || ', ''new code'')');
  r := r || pg_temp.run_case('S13 old code is rejected for check-in', U2,
    format('select pg_temp.assert_true((public.check_in(%L))->>''result'' = ''rejected'', ''old code'')', code));
  select qr_settings.code into code from public.qr_settings;

  -- ===== PHASE 7: location check (only T1 open; U6 tries as a walk-in) =====
  update public.classes set active = false where id in (T3, T4);
  update public.classes set active = true where id = T1;
  update public.settings set location_check = true, facility_latitude = 41.0000, facility_longitude = 29.0000,
    location_radius_m = 150, location_accuracy_m = 200;
  r := r || pg_temp.run_case('K1 missing location is rejected', U6,
    format('select pg_temp.assert_true((public.check_in(%L))->>''location_issue'' = ''true'', ''no location'')', code));
  r := r || pg_temp.run_case('K2 location far from facility is rejected', U6,
    format('select pg_temp.assert_true((public.check_in(%L, 41.1, 29.1, 10))->>''result'' = ''rejected'', ''too far'')', code));
  r := r || pg_temp.run_case('K3 low accuracy is rejected', U6,
    format('select pg_temp.assert_true((public.check_in(%L, 41.0, 29.0, 500))->>''location_issue'' = ''true'', ''accuracy'')', code));
  r := r || pg_temp.run_case('K4 invalid coordinates are treated as missing location', U6,
    format('select pg_temp.assert_true((public.check_in(%L, 999, 999, 10))->>''location_issue'' = ''true'', ''invalid'')', code));
  r := r || pg_temp.run_case('K5 location near facility is accepted', U6,
    format('select pg_temp.assert_true((public.check_in(%L, 41.0005, 29.0005, 20))->>''result'' = ''ok'', ''nearby'')', code));
  r := r || pg_temp.run_case('K6 successful check-in records distance', null,
    format('select pg_temp.assert_true((select distance_m from public.attendance where member_id = %L and class_id = %L) between 50 and 100, ''distance'')', U6, T1));
  r := r || pg_temp.run_case('K7 all accepted and rejected attempts are recorded', H,
    format('select pg_temp.assert_true((select count(*) from public.attendance_attempts where member_id = %L) >= 5, ''attempt record'')', U6));
  r := r || pg_temp.run_case('K8 member cannot see attempt records', U6,
    'select pg_temp.assert_true((select count(*) from public.attendance_attempts) = 0, ''attempts hidden'')');
  r := r || pg_temp.run_case('K9 location check cannot be enabled without coordinates', null,
    'update public.settings set facility_latitude = null', 'settings_location_coordinates');

  -- ===== PHASE 8: invalid code limit (8 in 10 minutes) =====
  update public.settings set location_check = false;
  update public.classes set active = true where id = T1;
  r := r || pg_temp.run_case('R1 eight invalid code attempts', U2,
    'select sum(((public.check_in(''AAAAAA''))->>''result'' = ''rejected'')::int) from generate_series(1, 7)');
  r := r || pg_temp.run_case('R2 even correct code is blocked after the limit', U2,
    format('select pg_temp.assert_true((public.check_in(%L))->>''message'' like ''Too many%%'', ''limit'')', code));

  raise exception E'RESULT: % test, % passed. FAILURES:\n%',
    cardinality(r),
    (select count(*) from unnest(r) x where x like 'PASSED%'),
    coalesce((select string_agg(x, E'\n') from unnest(r) x where x not like 'PASSED%'), 'none');
end $t$;
