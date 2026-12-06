-- Extra features test: zero capacity, class details, instructor notes, completed classes, cancellation requests, and member deletion.
-- It intentionally raises an error at the end, rolling back every change.
-- Run: supabase db query --remote --yes -f supabase/tests/stage4_extras.sql
-- Do not run near midnight (before 00:40 or after 22:30).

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
  A  uuid := 'cccccccc-0000-4000-8000-000000000001';
  H  uuid := 'cccccccc-0000-4000-8000-000000000002';
  U1 uuid := 'cccccccc-0000-4000-8000-000000000003';
  U2 uuid := 'cccccccc-0000-4000-8000-000000000004';
  U3 uuid := 'cccccccc-0000-4000-8000-000000000005';
  U4 uuid := 'cccccccc-0000-4000-8000-000000000006';
  D date := (now() at time zone 'Europe/Istanbul')::date;
  now_time time := (now() at time zone 'Europe/Istanbul')::time;
  r text[] := '{}';
  T0 uuid; TF uuid; TH uuid; TP uuid;
  bk_u2 uuid;
  cr_p uuid;
begin
  if now_time < '00:40' or now_time > '22:30' then
    raise exception 'Test cannot run near midnight (time: %).', now_time;
  end if;

  insert into auth.users (id, email, aud, role)
  select x, 'test4_' || right(x::text, 2) || '@members.flexpass', 'authenticated', 'authenticated'
  from unnest(array[A, H, U1, U2, U3, U4]) x;
  insert into public.profiles (id, username, full_name, role) values
    (A, 'test4_a', 'Test Admin', 'admin'), (H, 'test4_h', 'Test Instructor', 'instructor'),
    (U1, 'test4_u1', 'Test Member 1', 'member'), (U2, 'test4_u2', 'Test Member 2', 'member'),
    (U3, 'test4_u3', 'Test Member 3', 'member'), (U4, 'test4_u4', 'Test Member 4', 'member');
  update public.settings set cancel_days_before = 1, cancel_cutoff_time = '20:00', checkin_closes_min_after = 10,
    penalties_start_at = now() - interval '2 days';

  -- T0: capacity 0, three weekdays later (single). TF: capacity 4, three weekdays later (single).
  -- TH repeats weekly on the weekday three days from now. TP started 20 minutes ago; U3 was booked and did not attend.
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('Basics', H, D + 3, '10:00', '11:00', 0) returning id into T0;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity, details) values ('Technique', H, D + 3, '12:00', '13:00', 4, 'Default details') returning id into TF;
  insert into public.classes (name, instructor_id, weekday, start_time, end_time, capacity, details)
    values ('Training', H, extract(isodow from D + 3)::smallint, '15:00', '16:00', 4, 'Weekly details') returning id into TH;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity)
    values ('Trial', H, D, now_time - interval '20 minutes', now_time - interval '10 minutes', 4) returning id into TP;
  insert into public.bookings (class_id, member_id, booking_type, session_date, status, decided_at) values
    (TF, U1, 'single', D + 3, 'approved', now()),
    (TP, U3, 'single', D, 'approved', now());
  insert into public.bookings (class_id, member_id, booking_type, start_date, status, decided_at)
    values (TH, U2, 'weekly', D, 'approved', now()) returning id into bk_u2;

  -- ===== CAPACITY =====
  r := r || pg_temp.run_case('K1 member cannot request class with capacity zero', U4,
    format('select public.request_booking(%L, ''single'', %L)', T0, D + 3), 'Member booking is closed');
  r := r || pg_temp.run_case('K2 instructor adds member to class with capacity zero', H,
    format('select public.add_member_to_class(%L, %L, ''single'', %L)', T0, U4, D + 3));
  r := r || pg_temp.run_case('K3 capacity cannot be 51', H,
    format('update public.classes set capacity = 51 where id = %L', TF), 'classes_capacity_check');
  r := r || pg_temp.run_case('K4 capacity can be 50', H,
    format('update public.classes set capacity = 50 where id = %L', TF));

  -- ===== DETAILS =====
  r := r || pg_temp.run_case('D1 member sees default details', U2,
    format('select pg_temp.assert_true((select details from public.session_list(%L, %L) where class_id = %L) = ''Weekly details'', ''details'')', D + 3, D + 3, TH));
  r := r || pg_temp.run_case('D2 instructor changes details for one date', H,
    format('select public.save_session_details(%L, %L, ''Custom this week'')', TH, D + 3));
  r := r || pg_temp.run_case('D3 custom details on that date and defaults next week', U2,
    format('select pg_temp.assert_true((select details from public.session_list(%L, %L) where class_id = %L and session_date = %L) = ''Custom this week'' and (select details from public.session_list(%L, %L) where class_id = %L and session_date = %L) = ''Weekly details'', ''custom details'')',
      D, D + 13, TH, D + 3, D, D + 13, TH, D + 10));
  r := r || pg_temp.run_case('D4 member cannot change details', U2,
    format('select public.save_session_details(%L, %L, ''x'')', TH, D + 3), 'Instructor or administrator access');
  r := r || pg_temp.run_case('D5 empty body removes custom details', H,
    format('select public.save_session_details(%L, %L, ''  ''); select pg_temp.assert_true((select count(*) from public.session_details where class_id = %L) = 0, ''deleted'')', TH, D + 3, TH));
  r := r || pg_temp.run_case('D6 details cannot be set for wrong day', H,
    format('select public.save_session_details(%L, %L, ''x'')', TH, D + 4), 'no class on this date');

  -- ===== INSTRUCTOR NOTES / COMPLETED CLASSES =====
  r := r || pg_temp.run_case('N1 instructor writes note for completed class', H,
    format('select public.save_instructor_note(%L, %L, ''Good training session'')', TP, D));
  r := r || pg_temp.run_case('N2 administrator sees note in completed classes', A,
    format('select pg_temp.assert_true((select note from public.completed_classes(%L, %L) where class_id = %L) = ''Good training session'', ''not'')', D - 1, D, TP));
  r := r || pg_temp.run_case('N3 completed classes include note author', A,
    format('select pg_temp.assert_true((select note_author from public.completed_classes(%L, %L) where class_id = %L) = ''Test Instructor'', ''written_by'')', D - 1, D, TP));
  r := r || pg_temp.run_case('N4 unfinished class is absent from completed list', A,
    format('select pg_temp.assert_true((select count(*) from public.completed_classes(%L, %L) where class_id = %L) = 0, ''unfinished'')', D, D + 3, TF));
  r := r || pg_temp.run_case('N5 note can be written before class', A,
    format('select public.save_instructor_note(%L, %L, ''Plan: technique'')', TF, D + 3));
  r := r || pg_temp.run_case('N6 member cannot see notes', U1,
    'select pg_temp.assert_true((select count(*) from public.session_notes) = 0, ''notes hidden'')');
  r := r || pg_temp.run_case('N7 member cannot write note', U1,
    format('select public.save_instructor_note(%L, %L, ''x'')', TF, D + 3), 'Instructor or administrator access');
  r := r || pg_temp.run_case('N8 member cannot fetch completed classes', U1,
    format('select * from public.completed_classes(%L, %L)', D - 1, D), 'Instructor or administrator access');

  -- ===== CANCELLATION REQUEST: SINGLE SESSION (U1, TF) =====
  r := r || pg_temp.run_case('I1 approved single booking cannot be cancelled directly', U1,
    format('select public.cancel_booking((select id from public.bookings where member_id = %L and class_id = %L))', U1, TF), 'cancellation request');
  r := r || pg_temp.run_case('I2 short note is rejected', U1,
    format('select public.submit_cancellation_request(%L, %L, ''a'')', TF, D + 3), 'at least three characters');
  r := r || pg_temp.run_case('I3 request is submitted', U1,
    format('select public.submit_cancellation_request(%L, %L, ''I have an exam'')', TF, D + 3));
  r := r || pg_temp.run_case('I4 second request for same class fails', U1,
    format('select public.submit_cancellation_request(%L, %L, ''Again'')', TF, D + 3), 'already have a pending request');
  r := r || pg_temp.run_case('I5 instructor received request notification', H,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''cancellation_request'') >= 1, ''notification'')');
  r := r || pg_temp.run_case('I6 member sees pending status in session list', U1,
    format('select pg_temp.assert_true((select cancellation_request_status from public.session_list(%L, %L) where class_id = %L) = ''pending'', ''list'')', D + 3, D + 3, TF));
  r := r || pg_temp.run_case('I7 member cannot decide', U1,
    format('select public.decide_cancellation_request((select id from public.cancellation_requests where member_id = %L), true)', U1), 'Instructor or admin only');
  r := r || pg_temp.run_case('I8 instructor approves and booking is cancelled', H,
    format('select public.decide_cancellation_request((select id from public.cancellation_requests where member_id = %L), true)', U1));
  r := r || pg_temp.run_case('I9 booking was cancelled', null,
    format('select pg_temp.assert_true((select status from public.bookings where member_id = %L and class_id = %L) = ''cancelled'', ''cancelled'')', U1, TF));
  r := r || pg_temp.run_case('I10 member received approval but no removal notice', U1,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''cancellation_approved'') = 1 and (select count(*) from public.notifications where type in (''removed'', ''cancelled'')) = 0, ''notification'')');

  -- ===== CANCELLATION REQUEST: WEEKLY (U2, TH), REJECTED THEN APPROVED =====
  r := r || pg_temp.run_case('W1 old cannot-attend route is disabled', U2,
    format('select public.cannot_attend_this_week(%L, %L)', bk_u2, D + 3), 'Use the cancellation request');
  r := r || pg_temp.run_case('W2 request for weekly class', U2,
    format('select public.submit_cancellation_request(%L, %L, ''I am ill'')', TH, D + 3));
  r := r || pg_temp.run_case('W3 instructor rejects with note', H,
    format('select public.decide_cancellation_request((select id from public.cancellation_requests where member_id = %L and status = ''pending''), false, ''Capacity is low'')', U2));
  r := r || pg_temp.run_case('W4 member received rejection notification with note', U2,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''cancellation_rejected'' and body like ''%Capacity is low%'') = 1, ''rejection'')');
  r := r || pg_temp.run_case('W5 booking remains after rejection and no exception exists', null,
    format('select pg_temp.assert_true((select count(*) from public.booking_exceptions where booking_id = %L) = 0, ''no exceptions'')', bk_u2));
  r := r || pg_temp.run_case('W6 new request and withdrawal', U2,
    format('select public.submit_cancellation_request(%L, %L, ''I am ill again''); select public.withdraw_cancellation_request((select id from public.cancellation_requests where member_id = %L and status = ''pending''))', TH, D + 3, U2));
  r := r || pg_temp.run_case('W7 repeat request and approval create weekly exception', U2,
    format('select public.submit_cancellation_request(%L, %L, ''I really am ill'')', TH, D + 3));
  r := r || pg_temp.run_case('W8 approval', H,
    format('select public.decide_cancellation_request((select id from public.cancellation_requests where member_id = %L and status = ''pending''), true)', U2));
  r := r || pg_temp.run_case('W9 exception exists and weekly booking continues', null,
    format('select pg_temp.assert_true((select count(*) from public.booking_exceptions where booking_id = %L and session_date = %L) = 1 and (select status from public.bookings where id = %L) = ''approved'', ''exception'')', bk_u2, D + 3, bk_u2));
  r := r || pg_temp.run_case('W10 approval does not send separate cannot-attend notice', H,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''cannot_attend'') = 0, ''silent'')');

  -- ===== AFTER CLASS: NO CANCELLATION REQUEST; APPEAL ANY PENALTY =====
  r := r || pg_temp.run_case('M1 5-point no-show penalty was created', null,
    format('select public.process_no_shows(); select pg_temp.assert_true((select points from public.penalties where member_id = %L and class_id = %L and status = ''active'') = 5, ''no_show'')', U3, TP));
  r := r || pg_temp.run_case('M2 cancellation request cannot be submitted after class starts', U3,
    format('select public.submit_cancellation_request(%L, %L, ''I had an accident'')', TP, D), 'Cancellation requests close');
  r := r || pg_temp.run_case('M7 cannot request cancellation after check-in', A,
    format('insert into public.attendance (class_id, session_date, member_id) values (%L, %L, %L)', TP, D, U4));
  r := r || pg_temp.run_case('M8 unbooked member request after class is rejected', U4,
    format('select public.submit_cancellation_request(%L, %L, ''I actually attended'')', TP, D), 'Cancellation requests close');

  -- ===== PAST DEADLINE (BEFORE CLASS) =====
  update public.settings set cancel_days_before = 14;
  r := r || pg_temp.run_case('S1 late request is submitted and marked past deadline', U4,
    format('select public.submit_cancellation_request(%L, %L, ''Something came up at the last minute''); select pg_temp.assert_true((select deadline_passed and not class_started from public.cancellation_requests where member_id = %L and class_id = %L), ''deadline'')', T0, D + 3, U4, T0));
  r := r || pg_temp.run_case('S2 instructor received past-deadline notification', H,
    'select pg_temp.assert_true((select count(*) from public.notifications where title like ''⏰%'') >= 1, ''title'')');
  update public.settings set cancel_days_before = 1;

  -- ===== MEMBER DELETION =====
  r := r || pg_temp.run_case('X1 member with booking, attendance, request, and notification is deleted', null,
    format('delete from auth.users where id = %L', U4));
  r := r || pg_temp.run_case('X2 no related member data remains', null,
    format('select pg_temp.assert_true((select count(*) from public.bookings where member_id = %L) + (select count(*) from public.attendance where member_id = %L) + (select count(*) from public.cancellation_requests where member_id = %L) + (select count(*) from public.notifications where recipient_id = %L) + (select count(*) from public.profiles where id = %L) = 0, ''remaining data'')', U4, U4, U4, U4, U4));

  raise exception E'RESULT: % test, % passed. FAILURES:\n%',
    cardinality(r),
    (select count(*) from unnest(r) x where x like 'PASSED%'),
    coalesce((select string_agg(x, E'\n') from unnest(r) x where x not like 'PASSED%'), 'none');
end $t$;
