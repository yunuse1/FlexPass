-- Stage 2 rule test. It intentionally raises an error at the end, rolling back every change.
-- Run: supabase db query --remote --yes -f supabase/tests/stage2_rules.sql
-- Results appear in the error message ("RESULT: N tests, N passed"); no changes persist.

create function pg_temp.assert_true(p_condition boolean, p_message text) returns boolean
language plpgsql as $f$
begin
  if p_condition is not true then raise exception 'UNEXPECTED: %', p_message; end if;
  return true;
end $f$;

-- Run as postgres when p_user is null, otherwise as that authenticated user.
-- A null p_expected means success; otherwise expect that text in the error message.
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
  A uuid := 'aaaaaaaa-0000-4000-8000-000000000001';
  H uuid := 'aaaaaaaa-0000-4000-8000-000000000002';
  U1 uuid := 'aaaaaaaa-0000-4000-8000-000000000003';
  U2 uuid := 'aaaaaaaa-0000-4000-8000-000000000004';
  U3 uuid := 'aaaaaaaa-0000-4000-8000-000000000005';
  Z uuid := 'aaaaaaaa-0000-4000-8000-000000000006';
  D date := (now() at time zone 'Europe/Istanbul')::date + 2;
  dow int;
  r text[] := '{}';
  class_id text := '(select id from public.classes where instructor_id = ''aaaaaaaa-0000-4000-8000-000000000002'' and class_date is null)';
  one_off_class_id text := '(select id from public.classes where instructor_id = ''aaaaaaaa-0000-4000-8000-000000000002'' and class_date is not null)';
  bk_u1 text := format('(select id from public.bookings where member_id = %L and booking_type = ''weekly'' and status in (''pending'',''approved''))', 'aaaaaaaa-0000-4000-8000-000000000003');
  bk_u3 text := format('(select id from public.bookings where member_id = %L and booking_type = ''weekly'' and status in (''pending'',''approved''))', 'aaaaaaaa-0000-4000-8000-000000000005');
  bk_u2 text := format('(select id from public.bookings where member_id = %L and booking_type = ''single'' and status in (''pending'',''approved'') order by session_date limit 1)', 'aaaaaaaa-0000-4000-8000-000000000004');
begin
  dow := extract(isodow from D)::int;

  insert into auth.users (id, email, aud, role) values
    (A, 'test_a@members.flexpass', 'authenticated', 'authenticated'),
    (H, 'test_h@members.flexpass', 'authenticated', 'authenticated'),
    (U1, 'test_u1@members.flexpass', 'authenticated', 'authenticated'),
    (U2, 'test_u2@members.flexpass', 'authenticated', 'authenticated'),
    (U3, 'test_u3@members.flexpass', 'authenticated', 'authenticated'),
    (Z, 'test_z@members.flexpass', 'authenticated', 'authenticated');
  insert into public.profiles (id, username, full_name, role, must_change_password) values
    (A, 'test_a', 'Test Admin', 'admin', false),
    (H, 'test_h', 'Test Instructor', 'instructor', false),
    (U1, 'test_u1', 'Test Member 1', 'member', false),
    (U2, 'test_u2', 'Test Member 2', 'member', false),
    (U3, 'test_u3', 'Test Member 3', 'member', false),
    (Z, 'test_z', 'Test Z', 'member', true);
  update public.profiles set phone = '0532 000 00 00' where id = H;
  -- Booking requires an active membership: admin assigns Monthly Unlimited to the test members.
  r := r || pg_temp.run_case('00a U1 receives a membership', A, format('select public.membership_assign(%L, (select id from public.membership_plans where name = ''Monthly Unlimited''), null, null, null)', U1));
  r := r || pg_temp.run_case('00b U2 receives a membership', A, format('select public.membership_assign(%L, (select id from public.membership_plans where name = ''Monthly Unlimited''), null, null, null)', U2));
  r := r || pg_temp.run_case('00c U3 receives a membership', A, format('select public.membership_assign(%L, (select id from public.membership_plans where name = ''Monthly Unlimited''), null, null, null)', U3));
  -- Set the default cancellation rule (20:00 one day before). D is two days away, so the deadline is open.
  update public.settings set cancel_days_before = 1, cancel_cutoff_time = '20:00';

  -- CLASS INSERT PERMISSIONS
  r := r || pg_temp.run_case('01 instructor adds a class', H, format(
    'insert into public.classes (name, instructor_id, weekday, start_time, end_time, capacity) values (%L, %L, %s, %L, %L, 2)',
    'Training', H, dow, '10:00', '11:00'));
  r := r || pg_temp.run_case('02 member cannot add a class', U1, format(
    'insert into public.classes (name, instructor_id, weekday, start_time, end_time, capacity) values (%L, %L, %s, %L, %L, 2)',
    'Technique', H, dow, '10:00', '11:00'), 'row-level security');
  r := r || pg_temp.run_case('03 member cannot instruct a class', H, format(
    'insert into public.classes (name, instructor_id, weekday, start_time, end_time, capacity) values (%L, %L, %s, %L, %L, 2)',
    'Technique', U1, dow, '10:00', '11:00'), 'not an active instructor');
  r := r || pg_temp.run_case('03b administrator cannot instruct a class', H, format(
    'insert into public.classes (name, instructor_id, weekday, start_time, end_time, capacity) values (%L, %L, %s, %L, %L, 2)',
    'Technique', A, dow, '10:00', '11:00'), 'not an active instructor');
  -- Class names are free text now (the four-name trigger was dropped in the generalize migration): insert succeeds, then is removed.
  r := r || pg_temp.run_case('03c custom class name is accepted', H, format(
    'insert into public.classes (name, instructor_id, weekday, start_time, end_time, capacity) values (%L, %L, %s, %L, %L, 2)',
    'Swimming', H, dow, '10:00', '11:00'));
  r := r || pg_temp.run_case('03c2 cleanup', null, 'delete from public.classes where name = ''Swimming''');
  r := r || pg_temp.run_case('03d capacity cannot be 51', H, format(
    'insert into public.classes (name, instructor_id, weekday, start_time, end_time, capacity) values (%L, %L, %s, %L, %L, 51)',
    'Technique', H, dow, '10:00', '11:00'), 'classes_capacity_check');
  r := r || pg_temp.run_case('03e capacity cannot be empty', H, format(
    'insert into public.classes (name, instructor_id, weekday, start_time, end_time) values (%L, %L, %s, %L, %L)',
    'Technique', H, dow, '10:00', '11:00'), 'capacity');

  -- BOOKING REQUESTS
  r := r || pg_temp.run_case('04 U1 requests a weekly booking', U1, format('select pg_temp.assert_true((public.request_booking(%s, ''weekly'')->>''full'')::boolean is false, ''booking request reported full'')', class_id));
  r := r || pg_temp.run_case('05 U1 repeats the same request', U1, format('select public.request_booking(%s, ''weekly'')', class_id), 'already have a booking');
  r := r || pg_temp.run_case('06 U2 requests a single booking', U2, format('select pg_temp.assert_true((public.request_booking(%s, ''single'', %L)->>''full'')::boolean is false, ''booking request reported full'')', class_id, D));
  r := r || pg_temp.run_case('07 U2 requests the wrong day', U2, format('select public.request_booking(%s, ''single'', %L)', class_id, D + 1), 'Invalid session date');
  r := r || pg_temp.run_case('08 U3 requests a weekly booking', U3, format('select pg_temp.assert_true((public.request_booking(%s, ''weekly'')->>''full'')::boolean is false, ''booking request reported full'')', class_id));
  r := r || pg_temp.run_case('09 member who has not changed password is blocked', Z, format('select public.request_booking(%s, ''weekly'')', class_id), 'Change your password');
  r := r || pg_temp.run_case('10 instructor cannot book a class', H, format('select public.request_booking(%s, ''weekly'')', class_id), 'Members only');
  r := r || pg_temp.run_case('11 member sees only own booking', U1,
    'select pg_temp.assert_true((select count(*) from public.bookings) = 1, ''U1 booking count'')');
  r := r || pg_temp.run_case('12 member cannot approve a booking', U1, format('select public.decide_booking(%s, true)', bk_u1), 'Instructor or admin only');

  -- APPROVAL AND CAPACITY (2)
  r := r || pg_temp.run_case('13 instructor approves U1 weekly booking', H, format('select public.decide_booking(%s, true)', bk_u1));
  r := r || pg_temp.run_case('14 instructor approves U2 single booking', H, format('select public.decide_booking(%s, true)', bk_u2));
  r := r || pg_temp.run_case('15 occupancy on D is 2', null, format('select pg_temp.assert_true(public.session_occupancy(%s, %L) = 2, ''occupancy'')', class_id, D));
  r := r || pg_temp.run_case('16 U3 weekly booking cannot be approved when full', H, format('select public.decide_booking(%s, true)', bk_u3), 'Session full');
  r := r || pg_temp.run_case('17 approved request cannot be decided again', H, format('select public.decide_booking(%s, false)', bk_u1), 'already decided');

  -- CANNOT ATTEND THIS WEEK
  r := r || pg_temp.run_case('18 U1 cannot attend this week (request and instructor approval)', U1, format('select public.submit_cancellation_request(%s, %L, ''I cannot attend this week'')', class_id, D));
  r := r || pg_temp.run_case('18b instructor approves the request', H, 'select public.decide_cancellation_request((select id from public.cancellation_requests where status = ''pending'' order by created_at desc limit 1), true)');
  r := r || pg_temp.run_case('19 occupancy on D is 1', null, format('select pg_temp.assert_true(public.session_occupancy(%s, %L) = 1, ''occupancy'')', class_id, D));
  r := r || pg_temp.run_case('20 U3 is approved for the open place', H, format('select public.decide_booking(%s, true)', bk_u3));
  r := r || pg_temp.run_case('21 U1 cannot undo after the class fills', U1, format('select public.undo_cannot_attend(%s, %L)', bk_u1, D), 'now full');
  r := r || pg_temp.run_case('22 session list includes instructor name and status', U1, format(
    'select pg_temp.assert_true((select count(*) from public.session_list(%L, %L) o where o.instructor_name = ''Test Instructor'' and o.session_date = %L and o.booking_status = ''approved'' and o.cannot_attend) = 1, ''session list'')',
    D - 2, D + 4, D));

  -- CANCELLATION
  r := r || pg_temp.run_case('23 U2 cannot directly cancel an approved single booking', U2, format('select public.cancel_booking(%s)', bk_u2), 'cancellation request');
  r := r || pg_temp.run_case('23b U2 submits a request and instructor approves', U2, format('select public.submit_cancellation_request(%s, %L, ''I cannot attend'')', class_id, D));
  r := r || pg_temp.run_case('23c approval', H, 'select public.decide_cancellation_request((select id from public.cancellation_requests where status = ''pending'' order by created_at desc limit 1), true)');
  r := r || pg_temp.run_case('24 U2 cannot cancel another member booking', U2, format('select public.cancel_booking(%s)', bk_u3), 'Booking not found');
  r := r || pg_temp.run_case('24b future session is full from U1 and U3 weekly bookings', U2, format('select pg_temp.assert_true((public.request_booking(%s, ''single'', %L)->>''full'')::boolean is true, ''not full'')', class_id, D + 7));
  r := r || pg_temp.run_case('24c instructor sets capacity to 4', H, format('update public.classes set capacity = 4 where id = %s', class_id));
  r := r || pg_temp.run_case('25 U2 requests a future single booking', U2, format('select pg_temp.assert_true((public.request_booking(%s, ''single'', %L)->>''full'')::boolean is false, ''booking request reported full'')', class_id, D + 7));
  r := r || pg_temp.run_case('26 instructor approves', H, format('select public.decide_booking(%s, true)', bk_u2));
  -- Move the cancellation deadline to 14 days before class.
  r := r || pg_temp.run_case('27 instructor cannot change settings (zero rows)', H,
    'with u as (update public.settings set cancel_days_before = 14 returning 1) select pg_temp.assert_true(count(*) = 0, ''instructor changed settings'') from u');
  r := r || pg_temp.run_case('28 administrator changes settings', A,
    'with u as (update public.settings set cancel_days_before = 14 returning 1) select pg_temp.assert_true(count(*) = 1, ''admin setting'') from u');
  r := r || pg_temp.run_case('29 member cannot cancel single booking after deadline', U2, format('select public.cancel_booking(%s)', bk_u2), 'cancellation request');
  r := r || pg_temp.run_case('30 cannot-attend request fails after deadline', U3, format('select public.cannot_attend_this_week(%s, %L)', bk_u3, D), 'Use the cancellation request');
  r := r || pg_temp.run_case('31 instructor can cancel after deadline', H, format('select public.cancel_booking(%s)', bk_u2));
  r := r || pg_temp.run_case('32 weekly booking can be left regardless of deadline', U1, format('select pg_temp.assert_true(public.cancel_booking(%s), ''whatsapp'')', bk_u1));

  -- VISIBILITY
  r := r || pg_temp.run_case('33 member sees only own profile', U1,
    'select pg_temp.assert_true((select count(*) from public.profiles) = 1, ''profile count'')');
  r := r || pg_temp.run_case('34 instructor sees all profiles', H,
    'select pg_temp.assert_true((select count(*) from public.profiles) >= 6, ''profile count'')');
  r := r || pg_temp.run_case('35 member cannot see password requests', U1,
    'select pg_temp.assert_true((select count(*) from public.password_reset_requests) = 0, ''request'')');
  r := r || pg_temp.run_case('36 instructor cannot see password requests', H,
    'select pg_temp.assert_true((select count(*) from public.password_reset_requests) = 0, ''request'')');
  r := r || pg_temp.run_case('37 member cannot fetch participant list', U1, format('select * from public.session_participants(%s, %L)', class_id, D), 'Instructor or administrator access');

  -- ATTENDANCE
  r := r || pg_temp.run_case('38 instructor cannot insert attendance', H, format('insert into public.attendance (class_id, session_date, member_id) values (%s, %L, %L)', class_id, D, U3), 'row-level security');
  r := r || pg_temp.run_case('39 administrator inserts attendance', A, format('insert into public.attendance (class_id, session_date, member_id) values (%s, %L, %L)', class_id, D, U3));
  r := r || pg_temp.run_case('40 attendance on the wrong day fails', A, format('insert into public.attendance (class_id, session_date, member_id) values (%s, %L, %L)', class_id, D + 1, U3), 'does not run on that date');
  r := r || pg_temp.run_case('41 member sees own attendance', U3,
    'select pg_temp.assert_true((select count(*) from public.attendance) = 1, ''attendance'')');

  -- TRIGGERS
  r := r || pg_temp.run_case('42 U3 has an open booking before deactivation', null, format(
    'select pg_temp.assert_true((select count(*) from public.bookings where member_id = %L and status = ''approved'') = 1, ''open booking'')', U3));
  update public.profiles set active = false where id = U3;
  r := r || pg_temp.run_case('43 inactive member has no open booking', null, format(
    'select pg_temp.assert_true((select count(*) from public.bookings where member_id = %L and status in (''pending'',''approved'')) = 0, ''open booking'')', U3));
  r := r || pg_temp.run_case('44 deleting a class with history makes it inactive', H, format('select pg_temp.assert_true(public.delete_class(%s) = ''inactive'', ''inactive'')', class_id));

  -- SINGLE-SESSION CLASS
  r := r || pg_temp.run_case('T1 instructor adds a single-session class without weekday', H, format(
    'insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values (%L, %L, %L, %L, %L, 2)',
    'Basics', H, D + 1, '09:00', '10:00'));
  r := r || pg_temp.run_case('T2 weekday is calculated from date', null, format(
    'select pg_temp.assert_true((select weekday from public.classes where id = %s) = %s, ''weekday'')', one_off_class_id, extract(isodow from D + 1)::int));
  r := r || pg_temp.run_case('T3 past single-session class cannot be added', H, format(
    'insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values (%L, %L, %L, %L, %L, 2)',
    'Basics', H, D - 5, '09:00', '10:00'), 'cannot be scheduled in the past');
  r := r || pg_temp.run_case('T4 weekly request for single-session class fails', U1, format('select public.request_booking(%s, ''weekly'')', one_off_class_id), 'single session');
  r := r || pg_temp.run_case('T5 request one week after single-session class fails', U1, format('select public.request_booking(%s, ''single'', %L)', one_off_class_id, D + 8), 'Invalid session date');
  r := r || pg_temp.run_case('T6 request single-session class on its date', U1, format('select pg_temp.assert_true((public.request_booking(%s, ''single'', %L)->>''full'')::boolean is false, ''booking request reported full'')', one_off_class_id, D + 1));
  r := r || pg_temp.run_case('T7 session list shows one occurrence marked one-off', U1, format(
    'select pg_temp.assert_true((select count(*) from public.session_list(%L, %L) o where o.class_id = %s and o.one_off) = 1, ''list'')',
    D - 1, D + 13, one_off_class_id));
  r := r || pg_temp.run_case('T8 attendance on wrong date for single-session class fails', A, format(
    'insert into public.attendance (class_id, session_date, member_id) values (%s, %L, %L)', one_off_class_id, D + 8, U1), 'does not run on that date');
  r := r || pg_temp.run_case('T9 moving class date cancels old booking', H, format(
    'update public.classes set class_date = %L where id = %s', D + 8, one_off_class_id));
  r := r || pg_temp.run_case('T10 U1 has no open booking', null, format(
    'select pg_temp.assert_true((select count(*) from public.bookings where class_id = %s and status in (''pending'',''approved'')) = 0, ''open booking'')', one_off_class_id));

  -- INSTRUCTOR OR ADMINISTRATOR ADDS A MEMBER
  r := r || pg_temp.run_case('E1 member cannot add someone else', U1, format('select public.add_member_to_class(%s, %L, ''single'', %L)', one_off_class_id, U2, D + 8), 'Instructor or administrator access');
  r := r || pg_temp.run_case('E2 instructor adds member to single-session class', H, format('select public.add_member_to_class(%s, %L, ''single'', %L)', one_off_class_id, U2, D + 8));
  r := r || pg_temp.run_case('E3 added booking is approved', null, format(
    'select pg_temp.assert_true((select status from public.bookings where class_id = %s and member_id = %L and session_date = %L) = ''approved'', ''status'')', one_off_class_id, U2, D + 8));
  r := r || pg_temp.run_case('E4 same member cannot be added twice', H, format('select public.add_member_to_class(%s, %L, ''single'', %L)', one_off_class_id, U2, D + 8), 'already booked');
  r := r || pg_temp.run_case('E5 weekly booking cannot be added to single-session class', H, format('select public.add_member_to_class(%s, %L, ''weekly'')', one_off_class_id, U1), 'one-time class');
  r := r || pg_temp.run_case('E6 instructor cannot be added as member', A, format('select public.add_member_to_class(%s, %L, ''single'', %L)', one_off_class_id, H, D + 8), 'Only active members');
  r := r || pg_temp.run_case('E7 inactive member cannot be added', A, format('select public.add_member_to_class(%s, %L, ''single'', %L)', one_off_class_id, U3, D + 8), 'Only active members');
  r := r || pg_temp.run_case('E8 administrator adds member and fills capacity 2', A, format('select public.add_member_to_class(%s, %L, ''single'', %L)', one_off_class_id, U1, D + 8));
  r := r || pg_temp.run_case('E9 member cannot be added to full class', A, format('select public.add_member_to_class(%s, %L, ''single'', %L)', one_off_class_id, Z, D + 8), 'Class is full');
  r := r || pg_temp.run_case('E10a reactivate weekly class', H, format('update public.classes set active = true where id = %s', class_id));
  r := r || pg_temp.run_case('E10b U1 submits weekly request', U1, format('select pg_temp.assert_true((public.request_booking(%s, ''weekly'')->>''full'')::boolean is false, ''booking request reported full'')', class_id));
  r := r || pg_temp.run_case('E10c member with pending request cannot be added', H, format('select public.add_member_to_class(%s, %L, ''weekly'')', class_id, U1), 'already requested');
  r := r || pg_temp.run_case('E10d instructor adds U2 weekly booking', H, format('select public.add_member_to_class(%s, %L, ''weekly'')', class_id, U2));
  r := r || pg_temp.run_case('E11 added weekly booking has start date', null, format(
    'select pg_temp.assert_true((select start_date from public.bookings where class_id = %s and member_id = %L and booking_type = ''weekly'' and status = ''approved'') is not null, ''start'')', class_id, U2));

  -- NOTIFICATIONS
  r := r || pg_temp.run_case('N1 instructor received booking request notification', H,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''booking_request'') >= 1, ''booking_request'')');
  r := r || pg_temp.run_case('N2 administrator received booking request notification', A,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''booking_request'') >= 1, ''booking_request'')');
  r := r || pg_temp.run_case('N3 member received approval notification', U1,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''approved'') >= 1, ''approved'')');
  r := r || pg_temp.run_case('N4 instructor received cancellation request notification', H,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''cancellation_request'') >= 1, ''cancellation request'')');
  r := r || pg_temp.run_case('N5 instructor received booking cancellation notification', H,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''booking_cancelled'') >= 1, ''booking_cancelled'')');
  r := r || pg_temp.run_case('N6 member received added notification', U2,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''added'') >= 1, ''added'')');
  r := r || pg_temp.run_case('N7 instructor rejects U1 pending request', H, format('select public.decide_booking(%s, false)', bk_u1));
  r := r || pg_temp.run_case('N8 member received rejection notification', U1,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''rejected'' and not is_read) = 1, ''rejected'')');
  r := r || pg_temp.run_case('N9 member sees only own notifications', U1,
    format('select pg_temp.assert_true((select count(*) from public.notifications where recipient_id <> %L) = 0, ''another member notification'')', U1));
  r := r || pg_temp.run_case('N10 member marks own notification read', U1,
    'with u as (update public.notifications set is_read = true where not is_read returning 1) select pg_temp.assert_true(count(*) >= 1, ''is_read'') from u');
  r := r || pg_temp.run_case('N11 member cannot insert notification', U1, format(
    'insert into public.notifications (recipient_id, type, title, body) values (%L, ''x'', ''x'', ''x'')', U2), 'permission denied');
  r := r || pg_temp.run_case('N12 member cannot edit notification body', U1,
    'update public.notifications set body = ''x''', 'permission denied');
  r := r || pg_temp.run_case('N13 instructor does not receive withdrawn request notification', H,
    'select pg_temp.assert_true((select count(*) from public.notifications where type in (''request_withdrawn'', ''password_request'')) = 0, ''instructor'')');
  r := r || pg_temp.run_case('N14 member gets instructor phone for own booking', U2, format(
    'select pg_temp.assert_true(public.get_instructor_phone((select id from public.bookings where member_id = %L and booking_type = ''weekly'' and status = ''approved'')) = ''0532 000 00 00'', ''phone'')', U2));
  r := r || pg_temp.run_case('N15 member cannot get instructor phone for another booking', U1, format(
    'select pg_temp.assert_true(public.get_instructor_phone((select id from public.bookings where member_id = %L and booking_type = ''weekly'' and status = ''approved'')) is null, ''phone'')', U2));
  r := r || pg_temp.run_case('N16 format_date_long English', null,
    'select pg_temp.assert_true(public.format_date_long(''2026-11-25'') = ''25 November Wednesday'', ''format_date_long'')');

  -- SESSION ROSTER (NAMES ONLY)
  r := r || pg_temp.run_case('K1 member sees another member name in class', U1, format(
    'select pg_temp.assert_true((select count(*) from public.session_roster(%L, %L) where member_id = %L) >= 1, ''people'')', D, D + 13, U2));
  r := r || pg_temp.run_case('K2 returned columns contain names but no phones', U1,
    'select pg_temp.assert_true((select count(*) from information_schema.routines r join information_schema.parameters p on p.specific_name = r.specific_name where r.routine_name = ''session_roster'' and p.parameter_mode = ''OUT'' and p.parameter_name like ''%tel%'') = 0, ''phone column'')');
  r := r || pg_temp.run_case('K3 user who has not changed password cannot call', Z, format('select * from public.session_roster(%L, %L)', D, D + 6), 'Change your password');

  -- PROFILE
  r := r || pg_temp.run_case('P1 member edits own about text', U1,
    'with u as (update public.profiles set about = ''Hello'' where id = (select auth.uid()) returning 1) select pg_temp.assert_true(count(*) = 1, ''about'') from u');
  r := r || pg_temp.run_case('P2 member cannot edit another about text', U1, format(
    'with u as (update public.profiles set about = ''x'' where id = %L returning 1) select pg_temp.assert_true(count(*) = 0, ''other member'') from u', U2));
  r := r || pg_temp.run_case('P3 member cannot change own role', U1,
    'update public.profiles set role = ''admin'' where id = (select auth.uid())', 'permission denied');
  r := r || pg_temp.run_case('P4 member cannot change own phone this way', U1,
    'update public.profiles set phone = ''1'' where id = (select auth.uid())', 'permission denied');
  r := r || pg_temp.run_case('P5 about text cannot exceed 150 characters', U1,
    'update public.profiles set about = repeat(''a'', 151) where id = (select auth.uid())', 'check');
  r := r || pg_temp.run_case('P6 member cannot use another folder photo as profile photo', U1, format(
    'update public.profiles set photo_path = %L where id = (select auth.uid())', U2::text || '/a.jpg'), 'photo_path');
  r := r || pg_temp.run_case('P7 member can use own folder photo', U1, format(
    'update public.profiles set photo_path = %L where id = (select auth.uid())', U1::text || '/a.jpg'));
  r := r || pg_temp.run_case('P8 member cannot see another phone in facility list', U1, format(
    'select pg_temp.assert_true((select phone from public.facility_members() where id = %L) is null, ''phone'')', H));
  r := r || pg_temp.run_case('P8b instructor can see phone in facility list', H, format(
    'select pg_temp.assert_true((select phone from public.facility_members() where id = %L) = ''0532 000 00 00'', ''phone'')', H));
  r := r || pg_temp.run_case('P9 facility list excludes inactive members', U1, format(
    'select pg_temp.assert_true((select count(*) from public.facility_members() where id = %L) = 0, ''inactive'')', U3));
  r := r || pg_temp.run_case('P10 member adds photo to own folder', U1, format(
    'insert into storage.objects (bucket_id, name) values (''profile-photos'', %L)', U1::text || '/test.jpg'));
  r := r || pg_temp.run_case('P11 member cannot add photo to another folder', U1, format(
    'insert into storage.objects (bucket_id, name) values (''profile-photos'', %L)', U2::text || '/test.jpg'), 'row-level security');
  r := r || pg_temp.run_case('P12 another member can view photo', U2, format(
    'select pg_temp.assert_true((select count(*) from storage.objects where bucket_id = ''profile-photos'' and name = %L) = 1, ''visibility'')', U1::text || '/test.jpg'));
  -- Supabase already blocks direct SQL deletion; verify the Storage API deletion policy condition.
  r := r || pg_temp.run_case('P13 deletion policy allows only own folder', null,
    'select pg_temp.assert_true(exists (select 1 from pg_policies where schemaname = ''storage'' and tablename = ''objects'' and policyname = ''profile_photo_delete'' and cmd = ''DELETE'' and qual like ''%foldername%'' and qual like ''%auth.uid()%''), ''deletion policy'')');
  r := r || pg_temp.run_case('P14 signed-out user cannot view photos', null,
    'do $x$ begin perform set_config(''role'', ''anon'', true); perform pg_temp.assert_true((select count(*) from storage.objects where bucket_id = ''profile-photos'') = 0, ''anon''); end $x$');

  -- ANONYMOUS ACCESS
  r := r || pg_temp.run_case('45 signed-out user cannot read classes', null,
    'do $x$ begin perform set_config(''role'', ''anon'', true); perform count(*) from public.classes; end $x$', 'permission denied');

  raise exception E'RESULT: % test, % passed. FAILURES:\n%',
    cardinality(r),
    (select count(*) from unnest(r) x where x like 'PASSED%'),
    coalesce((select string_agg(x, E'\n') from unnest(r) x where x not like 'PASSED%'), 'none');
end $t$;
