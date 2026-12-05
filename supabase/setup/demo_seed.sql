-- FlexPass DEMO SEED (not a migration). Re-runnable: removes the demo rows first, then recreates them.
--
-- Prerequisite: the 8 demo auth users must exist. Create them (service_role key from ./.env) with
--   python3 supabase/setup/create_demo_users.py
-- which writes the generated passwords to docs/build/demo-accounts.local.md (gitignored).
-- Run: npx supabase db query --remote --yes -f supabase/setup/demo_seed.sql
--
-- Demo users: admin.demo (admin), coach.demo (instructor), ayse/mert/zeynep/can/elif/deniz.member (member).
-- All dates are relative to today (Europe/Istanbul), so the schedule always looks current.

create function pg_temp.uid(p_name text) returns uuid language plpgsql as $f$
declare v uuid;
begin
  select id into v from auth.users where email = p_name || '@members.flexpass';
  if v is null then raise exception 'Auth user % is missing: run create_demo_users.py first', p_name; end if;
  return v;
end $f$;

-- Class id by weekday + start time (weekly classes only).
create function pg_temp.cls(p_weekday int, p_start time) returns uuid language sql as $f$
  select id from public.classes
  where instructor_id = pg_temp.uid('coach.demo') and weekday = p_weekday and start_time = p_start and class_date is null
$f$;

-- k-th most recent occurrence of weekday p_weekday strictly before today.
create function pg_temp.past(p_weekday int, p_nth int default 1) returns date language sql as $f$
  select t - ((extract(isodow from t)::int - p_weekday + 6) % 7 + 1) - 7 * (p_nth - 1)
  from (select (now() at time zone 'Europe/Istanbul')::date as t) x
$f$;

do $seed$
declare
  today date := (now() at time zone 'Europe/Istanbul')::date;
  m_start date := date_trunc('month', now() at time zone 'Europe/Istanbul')::date;
  ids uuid[] := array[pg_temp.uid('admin.demo'), pg_temp.uid('coach.demo'), pg_temp.uid('ayse.member'), pg_temp.uid('mert.member'),
                      pg_temp.uid('zeynep.member'), pg_temp.uid('can.member'), pg_temp.uid('elif.member'), pg_temp.uid('deniz.member')];
  coach uuid := pg_temp.uid('coach.demo');
  adm uuid := pg_temp.uid('admin.demo');
  ayse uuid := pg_temp.uid('ayse.member');
  mert uuid := pg_temp.uid('mert.member');
  zeynep uuid := pg_temp.uid('zeynep.member');
  can uuid := pg_temp.uid('can.member');
  elif uuid := pg_temp.uid('elif.member');
  deniz uuid := pg_temp.uid('deniz.member');
  p_unl uuid; p_pack uuid; p_drop uuid;
  ms_ayse uuid; ms_mert uuid; ms_zeynep uuid; ms_can uuid; ms_elif uuid; ms_deniz uuid;
  full_cls uuid; full_date date; c_noshow uuid;
begin
  -- ===== 0) Clean previous demo data (children first) =====
  delete from public.penalty_appeals where member_id = any(ids);
  delete from public.penalties where member_id = any(ids);
  delete from public.attendance where member_id = any(ids);
  delete from public.waitlist where member_id = any(ids);
  delete from public.payments where member_id = any(ids);
  delete from public.memberships where member_id = any(ids);
  delete from public.bookings where member_id = any(ids);
  delete from public.notifications where recipient_id = any(ids);
  delete from public.classes where instructor_id = coach;

  -- ===== 1) Profiles (names, privacy consent, location consent) =====
  insert into public.profiles (id, username, full_name, role, phone, must_change_password, privacy_consent_at, location_consent) values
    (ids[1], 'admin.demo',    'Selin Aksoy',  'admin', '0532 111 00 01', false, now(), true),
    (ids[2], 'coach.demo',    'Burak Tan',    'instructor',  '0532 111 00 02', false, now(), true),
    (ayse,   'ayse.member',   'Ayse Demir',   'member',   '0532 111 00 03', false, now(), true),
    (mert,   'mert.member',   'Mert Kaya',    'member',   '0532 111 00 04', false, now(), true),
    (zeynep, 'zeynep.member', 'Zeynep Arslan','member',   '0532 111 00 05', false, now(), true),
    (can,    'can.member',    'Can Yildiz',   'member',   '0532 111 00 06', false, now(), true),
    (elif,   'elif.member',   'Elif Sahin',   'member',   '0532 111 00 07', false, now(), true),
    (deniz,  'deniz.member',  'Deniz Aydin',  'member',   '0532 111 00 08', false, now(), true)
  on conflict (id) do update set username = excluded.username, full_name = excluded.full_name, role = excluded.role,
    phone = excluded.phone, active = true, must_change_password = false, privacy_consent_at = excluded.privacy_consent_at,
    location_consent = excluded.location_consent;

  -- ===== 2) Facility settings (location check OFF for the demo; cancellation window stays at its default) =====
  update public.settings set facility_name = 'FlexPass Pilates Studio', facility_type = 'studio', location_check = false;

  -- ===== 3) Weekly class schedule (Mon-Sat; repeats every week, so this week and next week are covered) =====
  insert into public.classes (name, instructor_id, weekday, start_time, end_time, capacity, details) values
    ('Pilates Mat', coach, 1, '09:00', '10:00', 10, 'Bring your own mat.'),
    ('HIIT',        coach, 1, '18:30', '19:15', 12, null),
    ('Reformer',    coach, 2, '10:00', '11:00',  6, 'Small group, spring-load focus.'),
    ('Yoga',        coach, 2, '19:00', '20:00', 12, null),
    ('Pilates Mat', coach, 3, '09:30', '10:30', 10, null),
    ('Reformer',    coach, 3, '18:00', '19:00',  4, 'Evening reformer; fills up fast.'),
    ('Yoga',        coach, 4, '08:00', '09:00', 12, 'Morning flow.'),
    ('HIIT',        coach, 4, '19:30', '20:15',  8, null),
    ('Reformer',    coach, 5, '10:30', '11:30',  6, null),
    ('Pilates Mat', coach, 5, '18:00', '19:00',  8, null),
    ('Yoga',        coach, 6, '10:00', '11:00', 12, 'Weekend slow flow.'),
    ('HIIT',        coach, 6, '11:30', '12:15',  8, null);

  -- ===== 4) Memberships and payments =====
  select id into p_unl  from public.membership_plans where name = 'Monthly Unlimited';
  select id into p_pack from public.membership_plans where name = '8-Class Pack';
  select id into p_drop from public.membership_plans where name = 'Drop-in';

  -- Ayse: Monthly Unlimited, active
  insert into public.memberships (member_id, plan_id, start_date, end_date, credits_left, status, created_by)
    values (ayse, p_unl, today - 12, today + 17, null, 'active', adm) returning id into ms_ayse;
  -- Mert: 8-Class Pack, 3 credits left
  insert into public.memberships (member_id, plan_id, start_date, end_date, credits_left, status, created_by)
    values (mert, p_pack, today - 40, today + 19, 3, 'active', adm) returning id into ms_mert;
  -- Zeynep: Drop-in valid today
  insert into public.memberships (member_id, plan_id, start_date, end_date, credits_left, status, created_by)
    values (zeynep, p_drop, today, today, 1, 'active', adm) returning id into ms_zeynep;
  -- Can: 8-Class Pack, currently frozen
  insert into public.memberships (member_id, plan_id, start_date, end_date, credits_left, status, frozen_from, frozen_until, created_by)
    values (can, p_pack, today - 15, today + 44, 6, 'frozen', today - 1, today + 6, adm) returning id into ms_can;
  -- Elif: Monthly Unlimited, ends in 5 days
  insert into public.memberships (member_id, plan_id, start_date, end_date, credits_left, status, created_by)
    values (elif, p_unl, today - 25, today + 5, null, 'active', adm) returning id into ms_elif;
  -- Deniz: Monthly Unlimited, just started
  insert into public.memberships (member_id, plan_id, start_date, end_date, credits_left, status, created_by)
    values (deniz, p_unl, today - 3, today + 26, null, 'active', adm) returning id into ms_deniz;

  insert into public.payments (membership_id, member_id, amount, method, paid_at, note, recorded_by) values
    (ms_ayse,   ayse,   1500.00, 'card',     m_start + interval '1 day 10 hours',  'Monthly Unlimited', adm),
    (ms_mert,   mert,   1200.00, 'transfer', m_start - interval '10 days',         '8-Class Pack (last month)', adm),
    (ms_zeynep, zeynep,  200.00, 'cash',     now() - interval '2 hours',           'Drop-in', adm),
    (ms_can,    can,    1200.00, 'card',     m_start - interval '4 days',           '8-Class Pack (last month)', adm),
    (ms_elif,   elif,   1500.00, 'transfer', m_start - interval '20 days',          'Monthly Unlimited (last month)', adm),
    (ms_elif,   elif,    300.00, 'cash',     m_start + interval '1 day 15 hours',   'Add-on fee', adm),
    (ms_deniz,  deniz,  1500.00, 'cash',     m_start + interval '1 day 9 hours',    'Monthly Unlimited', adm);

  -- ===== 5) Bookings (approved weekly registrations; one pending request) =====
  insert into public.bookings (class_id, member_id, booking_type, start_date, status, decided_by, decided_at, created_at) values
    (pg_temp.cls(1, '09:00'), ayse, 'weekly', today - 30, 'approved', coach, now() - interval '30 days', now() - interval '30 days'),
    (pg_temp.cls(2, '19:00'), ayse, 'weekly', today - 30, 'approved', coach, now() - interval '30 days', now() - interval '30 days'),
    (pg_temp.cls(3, '09:30'), ayse, 'weekly', today - 30, 'approved', coach, now() - interval '30 days', now() - interval '30 days'),
    (pg_temp.cls(3, '09:30'), mert, 'weekly', today - 30, 'approved', coach, now() - interval '30 days', now() - interval '30 days'),
    (pg_temp.cls(2, '10:00'), mert, 'weekly', today - 30, 'approved', coach, now() - interval '30 days', now() - interval '30 days'),
    (pg_temp.cls(3, '09:30'), elif, 'weekly', today - 20, 'approved', coach, now() - interval '20 days', now() - interval '20 days'),
    (pg_temp.cls(5, '18:00'), elif, 'weekly', today - 20, 'approved', coach, now() - interval '20 days', now() - interval '20 days'),
    (pg_temp.cls(1, '18:30'), can,  'weekly', today - 14, 'approved', coach, now() - interval '14 days', now() - interval '14 days'),
    (pg_temp.cls(4, '19:30'), can,  'weekly', today - 14, 'approved', coach, now() - interval '14 days', now() - interval '14 days'),
    (pg_temp.cls(1, '18:30'), deniz,'weekly', today - 3,  'approved', coach, now() - interval '3 days',  now() - interval '3 days'),
    (pg_temp.cls(6, '11:30'), deniz,'weekly', today - 3,  'approved', coach, now() - interval '3 days',  now() - interval '3 days');
  -- Pending request awaiting the coach
  insert into public.bookings (class_id, member_id, booking_type, status)
    values (pg_temp.cls(6, '10:00'), deniz, 'weekly', 'pending');

  -- ===== 6) Full class: Wed 18:00 Reformer (capacity 4) + waitlist =====
  full_cls := pg_temp.cls(3, '18:00');
  full_date := public.next_session_date(3::smallint, '18:00'::time);
  insert into public.bookings (class_id, member_id, booking_type, start_date, status, decided_by, decided_at, created_at) values
    (full_cls, ayse, 'weekly', today - 30, 'approved', coach, now() - interval '30 days', now() - interval '30 days'),
    (full_cls, mert, 'weekly', today - 30, 'approved', coach, now() - interval '30 days', now() - interval '30 days'),
    (full_cls, elif, 'weekly', today - 20, 'approved', coach, now() - interval '20 days', now() - interval '20 days'),
    (full_cls, can,  'weekly', today - 14, 'approved', coach, now() - interval '14 days', now() - interval '14 days');
  insert into public.bookings (class_id, member_id, booking_type, session_date, status, decided_by, decided_at)
    values (full_cls, zeynep, 'single', full_date, 'approved', coach, now() - interval '1 hour');
  -- 5 bookings on a 4-seat class would overbook; Can (frozen, weekly) skips the next session instead.
  insert into public.booking_exceptions (booking_id, session_date)
    select id, full_date from public.bookings where class_id = full_cls and member_id = can and status = 'approved';
  insert into public.waitlist (class_id, session_date, member_id, position, status) values (full_cls, full_date, deniz, 1, 'waiting');

  -- ===== 7) Past attendance (check-in records) =====
  insert into public.attendance (class_id, session_date, member_id, source, status, scanned_at) values
    (pg_temp.cls(1, '09:00'), pg_temp.past(1, 1), ayse, 'qr', 'on_time', (pg_temp.past(1, 1) + time '08:52') at time zone 'Europe/Istanbul'),
    (pg_temp.cls(1, '09:00'), pg_temp.past(1, 2), ayse, 'qr', 'on_time', (pg_temp.past(1, 2) + time '08:55') at time zone 'Europe/Istanbul'),
    (pg_temp.cls(1, '18:30'), pg_temp.past(1, 1), can,  'qr', 'on_time', (pg_temp.past(1, 1) + time '18:20') at time zone 'Europe/Istanbul'),
    (pg_temp.cls(1, '18:30'), pg_temp.past(1, 1), deniz,'qr', 'last_minute', (pg_temp.past(1, 1) + time '18:29') at time zone 'Europe/Istanbul'),
    (pg_temp.cls(2, '19:00'), pg_temp.past(2, 1), ayse, 'qr', 'on_time', (pg_temp.past(2, 1) + time '18:50') at time zone 'Europe/Istanbul'),
    (pg_temp.cls(3, '09:30'), pg_temp.past(3, 1), ayse, 'qr', 'on_time', (pg_temp.past(3, 1) + time '09:20') at time zone 'Europe/Istanbul'),
    (pg_temp.cls(3, '09:30'), pg_temp.past(3, 1), elif, 'qr', 'late',       (pg_temp.past(3, 1) + time '09:36') at time zone 'Europe/Istanbul'),
    (pg_temp.cls(3, '09:30'), pg_temp.past(3, 2), mert, 'qr', 'on_time', (pg_temp.past(3, 2) + time '09:21') at time zone 'Europe/Istanbul'),
    (pg_temp.cls(3, '09:30'), pg_temp.past(3, 2), ayse, 'qr', 'on_time', (pg_temp.past(3, 2) + time '09:18') at time zone 'Europe/Istanbul'),
    (pg_temp.cls(2, '10:00'), pg_temp.past(2, 1), mert, 'qr', 'on_time', (pg_temp.past(2, 1) + time '09:48') at time zone 'Europe/Istanbul'),
    (pg_temp.cls(5, '18:00'), pg_temp.past(5, 1), elif, 'qr', 'on_time', (pg_temp.past(5, 1) + time '17:50') at time zone 'Europe/Istanbul');

  -- ===== 8) Penalties: late arrival, a no-show and an appeal on it =====
  insert into public.penalties (member_id, class_id, session_date, penalty_type, points, status, added_by) values
    (elif, pg_temp.cls(3, '09:30'), pg_temp.past(3, 1), 'late', 2, 'active', null);
  insert into public.penalties (member_id, class_id, session_date, penalty_type, points, status, added_by)
    values (mert, pg_temp.cls(3, '09:30'), pg_temp.past(3, 1), 'no_show', 5, 'active', null) returning id into c_noshow;
  insert into public.penalty_appeals (penalty_id, member_id, note, status)
    values (c_noshow, mert, 'I was sick that morning and could not message in time.', 'pending');

  -- Credits: Mert has attended classes from his pack (3 left).
  update public.memberships set credits_left = 3 where id = ms_mert;
end
$seed$;
