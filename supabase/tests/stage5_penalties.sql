-- Penalty system v2 test: manual penalties, types, cancellation, weekly booking exit, and appeals.
-- It intentionally raises an error at the end, rolling back every change.
-- Run: supabase db query --remote --yes -f supabase/tests/stage5_penalties.sql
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
  A  uuid := 'dddddddd-0000-4000-8000-000000000001';
  H  uuid := 'dddddddd-0000-4000-8000-000000000002';
  U1 uuid := 'dddddddd-0000-4000-8000-000000000003';
  U2 uuid := 'dddddddd-0000-4000-8000-000000000004';
  U3 uuid := 'dddddddd-0000-4000-8000-000000000005';
  U4 uuid := 'dddddddd-0000-4000-8000-000000000006';
  U5 uuid := 'dddddddd-0000-4000-8000-000000000007';
  U6 uuid := 'dddddddd-0000-4000-8000-000000000008';
  U7 uuid := 'dddddddd-0000-4000-8000-000000000009';
  U8 uuid := 'dddddddd-0000-4000-8000-00000000000a';
  U9 uuid := 'dddddddd-0000-4000-8000-00000000000b';
  D date := (now() at time zone 'Europe/Istanbul')::date;
  now_time time := (now() at time zone 'Europe/Istanbul')::time;
  r text[] := '{}';
  TW1 uuid; TW2 uuid; TW3 uuid; TW4 uuid; TP uuid; TH uuid;
  cr1 uuid; cr2 uuid; cr3 uuid; cr4 uuid; cr5 uuid; cr6 uuid;
  bk5 uuid; bk6 uuid; bk7 uuid; bk8 uuid; bk9 uuid;
  it1 uuid; it7 uuid;
  v_code text;
begin
  if now_time < '00:40' or now_time > '22:30' then
    raise exception 'Test cannot run near midnight (time: %).', now_time;
  end if;

  insert into auth.users (id, email, aud, role)
  select x, 'test5_' || right(x::text, 2) || '@members.flexpass', 'authenticated', 'authenticated'
  from unnest(array[A, H, U1, U2, U3, U4, U5, U6, U7, U8, U9]) x;
  insert into public.profiles (id, username, full_name, role) values
    (A, 'test5_a', 'Test Admin', 'admin'), (H, 'test5_h', 'Test Instructor', 'instructor'),
    (U1, 'test5_u1', 'Test Member 1', 'member'), (U2, 'test5_u2', 'Test Member 2', 'member'),
    (U3, 'test5_u3', 'Test Member 3', 'member'), (U4, 'test5_u4', 'Test Member 4', 'member'),
    (U5, 'test5_u5', 'Test Member 5', 'member'), (U6, 'test5_u6', 'Test Member 6', 'member'),
    (U7, 'test5_u7', 'Test Member 7', 'member'), (U8, 'test5_u8', 'Test Member 8', 'member'),
    (U9, 'test5_u9', 'Test Member 9', 'member');
  update public.settings set cancel_days_before = 1, cancel_cutoff_time = '20:00', checkin_closes_min_after = 10, checkin_opens_min_before = 30,
    on_time_min_before = 5, penalties_start_at = now() - interval '2 days';

  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('Basics', H, D + 3, '10:00', '11:00', 4) returning id into TW1;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('Technique', H, D + 4, '10:00', '11:00', 4) returning id into TW2;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('Trial', H, D + 5, '10:00', '11:00', 4) returning id into TW3;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity) values ('Training', H, D + 6, '10:00', '11:00', 4) returning id into TW4;
  insert into public.classes (name, instructor_id, class_date, start_time, end_time, capacity)
    values ('Trial', H, D, now_time - interval '20 minutes', now_time - interval '10 minutes', 4) returning id into TP;
  insert into public.classes (name, instructor_id, weekday, start_time, end_time, capacity)
    values ('Training', H, extract(isodow from D + 3)::smallint, '15:00', '16:00', 4) returning id into TH;
  insert into public.bookings (class_id, member_id, booking_type, session_date, status, decided_at) values
    (TW1, U1, 'single', D + 3, 'approved', now()), (TW2, U2, 'single', D + 4, 'approved', now()),
    (TW3, U3, 'single', D + 5, 'approved', now()), (TW4, U4, 'single', D + 6, 'approved', now()),
    (TP, U5, 'single', D, 'approved', now()), (TP, U6, 'single', D, 'approved', now());
  insert into public.bookings (class_id, member_id, booking_type, start_date, status, decided_at)
    values (TH, U7, 'weekly', D, 'approved', now()) returning id into bk7;
  insert into public.bookings (class_id, member_id, booking_type, start_date, status, decided_at)
    values (TH, U8, 'weekly', D, 'approved', now()) returning id into bk8;
  insert into public.bookings (class_id, member_id, booking_type, start_date, status, decided_at)
    values (TH, U9, 'weekly', D, 'approved', now()) returning id into bk9;
  insert into public.booking_exceptions (booking_id, session_date) values (bk9, D + 3);

  -- ===== TYPES =====
  r := r || pg_temp.run_case('T0 penalty types seeded (5 automatic and at least 5 manual)', U1,
    'select pg_temp.assert_true((select count(*) from public.penalty_types where automatic) = 5 and (select count(*) from public.penalty_types where not automatic) >= 5, ''types'')');
  r := r || pg_temp.run_case('T0b default points are last-minute 1, late 2, no-show 5, cancellation 2, late cancellation 3', U1,
    'select pg_temp.assert_true((select string_agg(code || points, '','' order by code) from public.penalty_types where automatic) = ''cancellation2,last_minute1,late2,late_cancellation3,no_show5'', ''points'')');
  r := r || pg_temp.run_case('T7 member cannot directly change penalty type', U1, 'update public.penalty_types set points = 0', 'permission denied');

  -- ===== CANCELLATION PENALTY =====
  r := r || pg_temp.run_case('P0 U1 submits request before deadline', U1,
    format('select public.submit_cancellation_request(%L, %L, ''I have an exam'')', TW1, D + 3));
  r := r || pg_temp.run_case('P0c U3 submits request', U3, format('select public.submit_cancellation_request(%L, %L, ''I am ill'')', TW3, D + 5));
  r := r || pg_temp.run_case('P0d U4 submits request', U4, format('select public.submit_cancellation_request(%L, %L, ''I have work'')', TW4, D + 6));
  update public.settings set cancel_days_before = 14;
  r := r || pg_temp.run_case('P0e U2 submits late request', U2,
    format('select public.submit_cancellation_request(%L, %L, ''I was late to notify you'')', TW2, D + 4));
  update public.settings set cancel_days_before = 1;
  select id into cr1 from public.cancellation_requests where member_id = U1;
  select id into cr2 from public.cancellation_requests where member_id = U2;
  select id into cr3 from public.cancellation_requests where member_id = U3;
  select id into cr4 from public.cancellation_requests where member_id = U4;

  r := r || pg_temp.run_case('P1 instructor approves with 2-point cancellation penalty for U1', H,
    format('select public.decide_cancellation_request(%L, true, null, true); select pg_temp.assert_true((select points from public.penalties where member_id = %L and class_id = %L and penalty_type = ''cancellation'' and status = ''active'') = 2, ''cancellation penalty'')', cr1, U1, TW1));
  r := r || pg_temp.run_case('P1b request records points and booking is cancelled', null,
    format('select pg_temp.assert_true((select penalty_points from public.cancellation_requests where id = %L) = 2 and (select status from public.bookings where member_id = %L and class_id = %L) = ''cancelled'', ''booking'')', cr1, U1, TW1));
  r := r || pg_temp.run_case('P2 late request approved with 3-point late cancellation penalty', A,
    format('select public.decide_cancellation_request(%L, true, ''Please give earlier notice next time'', true); select pg_temp.assert_true((select points from public.penalties where member_id = %L and penalty_type = ''late_cancellation'') = 3, ''late cancellation'')', cr2, U2));
  r := r || pg_temp.run_case('P2b late cancellation sanction is recorded', null,
    format('select pg_temp.assert_true((select sanction from public.penalties where member_id = %L and penalty_type = ''late_cancellation'') is null, ''sanction'')', U2));
  r := r || pg_temp.run_case('P3 approval without penalty leaves no penalty', H,
    format('select public.decide_cancellation_request(%L, true); select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L) = 0, ''no penalty'')', cr3, U3));
  r := r || pg_temp.run_case('P4 rejection with penalty flag leaves booking active and creates no penalty', H,
    format('select public.decide_cancellation_request(%L, false, ''You need to attend'', true); select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L) = 0 and (select status from public.bookings where member_id = %L and class_id = %L) = ''approved'', ''rejection'')', cr4, U4, U4, TW4));
  r := r || pg_temp.run_case('P5 approval notification tells member cancellation penalty', U1,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''cancellation_approved'' and body like ''%Cancellation penalty: 2 penalty points%'') = 1, ''notification'')');
  r := r || pg_temp.run_case('P6 penalty trigger is silenced and sends no separate notice', U1,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''penalty'') = 0, ''silent'')');
  r := r || pg_temp.run_case('P7 member cannot approve with penalty', U3, format('select public.decide_cancellation_request(%L, true, null, true)', cr4), 'Instructor or admin only');

  -- When class starts during a pending request, the no-show penalty is replaced or excused.
  r := r || pg_temp.run_case('Q0 no-shows are processed for U5 and U6', null,
    format('select public.process_no_shows(); select pg_temp.assert_true((select count(*) from public.penalties where class_id = %L and penalty_type = ''no_show'' and points = 5) = 2, ''no_show'')', TP));
  select id into bk5 from public.bookings where member_id = U5 and class_id = TP;
  select id into bk6 from public.bookings where member_id = U6 and class_id = TP;
  insert into public.cancellation_requests (booking_id, member_id, class_id, session_date, note) values (bk5, U5, TP, D, 'Told you this morning') returning id into cr5;
  insert into public.cancellation_requests (booking_id, member_id, class_id, session_date, note) values (bk6, U6, TP, D, 'My phone broke') returning id into cr6;
  r := r || pg_temp.run_case('Q1 approving with penalty converts no-show to one 2-point cancellation row', H,
    format('select public.decide_cancellation_request(%L, true, null, true); select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L and class_id = %L) = 1 and (select points from public.penalties where member_id = %L and class_id = %L) = 2 and (select penalty_type from public.penalties where member_id = %L and class_id = %L) = ''cancellation'', ''conversion'')', cr5, U5, TP, U5, TP, U5, TP));
  r := r || pg_temp.run_case('Q2 approval without penalty excuses no-show', H,
    format('select public.decide_cancellation_request(%L, true); select pg_temp.assert_true((select status from public.penalties where member_id = %L and class_id = %L) = ''excused'', ''excused'')', cr6, U6, TP));

  -- ===== LEAVING A WEEKLY BOOKING =====
  r := r || pg_temp.run_case('W1 leaving before deadline has no penalty', U7,
    format('select public.cancel_booking(%L); select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L) = 0, ''no penalty'')', bk7, U7));
  update public.settings set cancel_days_before = 14;
  r := r || pg_temp.run_case('W2 leaving after next class deadline creates 3 points for that date', U8,
    format('select public.cancel_booking(%L); select pg_temp.assert_true((select points from public.penalties where member_id = %L and penalty_type = ''late_cancellation'' and class_id = %L and session_date = %L) = 3, ''leaving penalty'')', bk8, U8, TH, D + 3));
  r := r || pg_temp.run_case('W3 member already marked cannot-attend gets no penalty when leaving', U9,
    format('select public.cancel_booking(%L); select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L) = 0, ''exception'')', bk9, U9));
  update public.settings set cancel_days_before = 1;
  r := r || pg_temp.run_case('W4 booking closes after leaving', null,
    format('select pg_temp.assert_true((select status from public.bookings where id = %L) = ''cancelled'', ''closed'')', bk8));

  -- ===== MANUAL PENALTIES =====
  r := r || pg_temp.run_case('E1 instructor adds 3-point equipment damage penalties to two members', H,
    format('select pg_temp.assert_true(public.add_penalties(array[%L, %L]::uuid[], ''equipment_damage'', %L, ''An oar broke'') = 2, ''count'')', U1, U2, D));
  r := r || pg_temp.run_case('E2 rows have points, sanction, note, and added_by without class link', null,
    format('select pg_temp.assert_true((select count(*) from public.penalties where penalty_type = ''equipment_damage'' and points = 3 and sanction is null and note_text = ''An oar broke'' and added_by = %L and class_id is null) = 2, ''row'')', H));
  r := r || pg_temp.run_case('E3 member cannot add penalty', U3, format('select public.add_penalties(array[%L]::uuid[], ''equipment_damage'', %L)', U4, D), 'Instructor or administrator access');
  r := r || pg_temp.run_case('E4 automatic type cannot be added manually', H, format('select public.add_penalties(array[%L]::uuid[], ''late'', %L)', U3, D), 'Invalid penalty type');
  r := r || pg_temp.run_case('E5 future session date is rejected', H, format('select public.add_penalties(array[%L]::uuid[], ''equipment_damage'', %L)', U3, D + 1), 'within the last 90 days');
  r := r || pg_temp.run_case('E6 date 91 days earlier is rejected', H, format('select public.add_penalties(array[%L]::uuid[], ''equipment_damage'', %L)', U3, D - 91), 'within the last 90 days');
  r := r || pg_temp.run_case('E7 no penalties added when target includes staff', H,
    format('select public.add_penalties(array[%L, %L]::uuid[], ''safety_violation'', %L)', U3, A, D), 'missing or inactive');
  r := r || pg_temp.run_case('E7b previous error added no penalties', null,
    format('select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L) = 0, ''partial'')', U3));
  r := r || pg_temp.run_case('E8 empty member list is rejected', H, format('select public.add_penalties(array[]::uuid[], ''equipment_damage'', %L)', D), 'Select at least one member');
  r := r || pg_temp.run_case('E9 administrator adds 5-point missed event penalty for U7', A,
    format('select public.add_penalties(array[%L]::uuid[], ''missed_event'', %L)', U7, D - 3));
  r := r || pg_temp.run_case('E10 member receives penalty notification with type, sanction, and note', U1,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''penalty'' and body like ''%Equipment damage%'' and body like ''%An oar broke%'') = 1, ''notification'')');
  r := r || pg_temp.run_case('E11 member total is cancellation 2 plus equipment damage 3', U1, 'select pg_temp.assert_true(public.my_penalty_total() = 5, ''total'')');
  r := r || pg_temp.run_case('E12 member sees own penalties but not others', U1,
    format('select pg_temp.assert_true((select count(*) from public.penalties) = 2 and (select count(*) from public.penalties where member_id <> %L) = 0, ''visibility'')', U1));
  r := r || pg_temp.run_case('E13 member cannot insert penalty directly', U1, format('insert into public.penalties (member_id, penalty_type, points, session_date) values (%L, ''equipment_damage'', 1, %L)', U1, D), 'permission denied');
  r := r || pg_temp.run_case('E14 member cannot change own penalty', U1, 'update public.penalties set points = 0', 'permission denied');

  -- ===== APPEALS =====
  r := r || pg_temp.run_case('I0 instructor cannot submit appeal', H,
    format('select public.submit_penalty_appeal((select id from public.penalties where member_id = %L and penalty_type = ''equipment_damage''), ''Unfair'')', U1), 'Only members can appeal');
  r := r || pg_temp.run_case('I1 appeal note cannot be too short', U1,
    format('select public.submit_penalty_appeal((select id from public.penalties where member_id = %L and penalty_type = ''equipment_damage''), ''x'')', U1), 'at least three characters');
  r := r || pg_temp.run_case('I2 cannot appeal another member penalty', U3,
    format('select public.submit_penalty_appeal((select id from public.penalties where member_id = %L and penalty_type = ''equipment_damage''), ''Unfair'')', U1), 'Penalty not found');
  r := r || pg_temp.run_case('I3 member submits appeal', U1,
    format('select public.submit_penalty_appeal((select id from public.penalties where member_id = %L and penalty_type = ''equipment_damage''), ''The oar was already cracked'')', U1));
  select id into it1 from public.penalty_appeals where member_id = U1;
  r := r || pg_temp.run_case('I4 second appeal for same penalty reports pending', U1,
    format('select public.submit_penalty_appeal((select id from public.penalties where member_id = %L and penalty_type = ''equipment_damage''), ''Again'')', U1), 'is pending');
  r := r || pg_temp.run_case('I5 instructor and administrator received notification', H,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''penalty_appeal'') = 1, ''notification'')');
  r := r || pg_temp.run_case('I6 instructor summary shows pending appeal count', H,
    format('select pg_temp.assert_true((select appeal_count from public.penalty_summary() where member_id = %L) = 1, ''summary'')', U1));
  r := r || pg_temp.run_case('I7 member cannot see another appeal', U2,
    'select pg_temp.assert_true((select count(*) from public.penalty_appeals) = 0, ''hidden'')');
  r := r || pg_temp.run_case('I8 member cannot decide appeal', U1, format('select public.decide_penalty_appeal(%L, true)', it1), 'Instructor or administrator access');
  r := r || pg_temp.run_case('I9 member cannot withdraw another appeal', U2, format('select public.withdraw_penalty_appeal(%L)', it1), 'Pending appeal not found');
  r := r || pg_temp.run_case('I10 member withdraws appeal', U1, format('select public.withdraw_penalty_appeal(%L)', it1));
  r := r || pg_temp.run_case('I11 withdrawn appeal does not count; member can appeal again', U1,
    format('select public.submit_penalty_appeal((select id from public.penalties where member_id = %L and penalty_type = ''equipment_damage''), ''I am writing again'')', U1));
  select id into it1 from public.penalty_appeals where member_id = U1 and status = 'pending';
  r := r || pg_temp.run_case('I12 instructor approves appeal and removes penalty', H,
    format('select public.decide_penalty_appeal(%L, true, ''You are right''); select pg_temp.assert_true((select status from public.penalties where member_id = %L and penalty_type = ''equipment_damage'') = ''excused'', ''deleted'')', it1, U1));
  r := r || pg_temp.run_case('I13 member total falls to 2', U1, 'select pg_temp.assert_true(public.my_penalty_total() = 2, ''total'')');
  r := r || pg_temp.run_case('I14 member receives only appeal approval notification', U1,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''penalty_appeal_approved'') = 1 and (select count(*) from public.notifications where type = ''penalty_excused'') = 0, ''notification'')');
  r := r || pg_temp.run_case('I15 removed penalty needs no appeal', U1,
    format('select public.submit_penalty_appeal((select id from public.penalties where member_id = %L and penalty_type = ''equipment_damage''), ''Again'')', U1), 'already removed');
  r := r || pg_temp.run_case('I16 rejection path: U7 appeals missed event penalty', U7,
    format('select public.submit_penalty_appeal((select id from public.penalties where member_id = %L and penalty_type = ''missed_event''), ''I was ill'')', U7));
  select id into it7 from public.penalty_appeals where member_id = U7;
  r := r || pg_temp.run_case('I17 administrator rejects and penalty remains', A,
    format('select public.decide_penalty_appeal(%L, false, ''No report''); select pg_temp.assert_true((select status from public.penalties where member_id = %L and penalty_type = ''missed_event'') = ''active'', ''remains'')', it7, U7));
  r := r || pg_temp.run_case('I18 member receives rejection with decision note', U7,
    'select pg_temp.assert_true((select count(*) from public.notifications where type = ''penalty_appeal_rejected'' and body like ''%No report%'') = 1, ''rejection notification'')');
  r := r || pg_temp.run_case('I19 rejected penalty cannot be appealed twice', U7,
    format('select public.submit_penalty_appeal((select id from public.penalties where member_id = %L and penalty_type = ''missed_event''), ''Once again'')', U7), 'already appealed');
  r := r || pg_temp.run_case('I20 decided appeal cannot be decided again', H, format('select public.decide_penalty_appeal(%L, true)', it7), 'already been decided');
  update public.penalties set created_at = now() - interval '15 days' where member_id = U2 and penalty_type = 'equipment_damage';
  r := r || pg_temp.run_case('I21 penalty older than 14 days cannot be appealed', U2,
    format('select public.submit_penalty_appeal((select id from public.penalties where member_id = %L and penalty_type = ''equipment_damage''), ''I was late'')', U2), 'window has ended');

  -- ===== PENALTY TYPE MANAGEMENT =====
  r := r || pg_temp.run_case('T1 instructor adds new penalty type', H, 'select public.add_penalty_type(''Phone use'', 2, ''Warning'')');
  select code into v_code from public.penalty_types where name = 'Phone use';
  r := r || pg_temp.run_case('T1b new type is manual and active', null,
    format('select pg_temp.assert_true((select not automatic and active and points = 2 from public.penalty_types where code = %L), ''type'')', v_code));
  r := r || pg_temp.run_case('T1c penalty is added with new type', H, format('select public.add_penalties(array[%L]::uuid[], %L, %L)', U3, v_code, D));
  r := r || pg_temp.run_case('T2 member cannot add type', U1, 'select public.add_penalty_type(''Trial'', 1)', 'Instructor or administrator access');
  r := r || pg_temp.run_case('T3 manual type cannot have zero points', H,
    format('select public.update_penalty_type(%L, ''Phone use'', 0, null, true)', v_code), 'at least one point');
  r := r || pg_temp.run_case('T4 automatic type changes only points and sanction', H,
    'select public.update_penalty_type(''no_show'', ''Different name'', 7, ''Warning'', false); select pg_temp.assert_true((select name = ''No-show'' and points = 7 and sanction = ''Warning'' and active from public.penalty_types where code = ''no_show''), ''automatic'')');
  r := r || pg_temp.run_case('T5 deactivated type can no longer be used', H,
    format('select public.update_penalty_type(%L, ''Phone use'', 2, null, false); select public.add_penalties(array[%L]::uuid[], %L, %L)', v_code, U4, v_code, D), 'Invalid penalty type');
  r := r || pg_temp.run_case('T6 changing type points does not change old penalties', null,
    format('select pg_temp.assert_true((select points from public.penalties where member_id = %L and class_id = %L) = 2, ''old penalty unchanged'')', U5, TP));

  -- ===== DELETING A MEMBER ALSO REMOVES APPEALS =====
  r := r || pg_temp.run_case('X1 member with appeal and penalty is deleted', null, format('delete from auth.users where id = %L', U7));
  r := r || pg_temp.run_case('X2 member penalty and appeal are removed', null,
    format('select pg_temp.assert_true((select count(*) from public.penalties where member_id = %L) + (select count(*) from public.penalty_appeals where member_id = %L) = 0, ''remaining data'')', U7, U7));

  raise exception E'RESULT: % test, % passed. FAILURES:\n%',
    cardinality(r),
    (select count(*) from unnest(r) x where x like 'PASSED%'),
    coalesce((select string_agg(x, E'\n') from unnest(r) x where x not like 'PASSED%'), 'none');
end $t$;
