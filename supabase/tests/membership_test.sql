-- Membership regression test. The final exception rolls back all fixtures.
-- Run on a linked Supabase project between 00:40-22:30 Istanbul time to avoid
-- today's check-in session crossing midnight.
create function pg_temp.check_true(p_ok boolean, p_message text)
returns void language plpgsql as $$
begin
  if p_ok is not true then raise exception 'FAILED: %',p_message; end if;
end;
$$;

create function pg_temp.call_as(p_user uuid, p_sql text)
returns text language plpgsql as $$
declare v_role text := current_user; v_result text;
begin
  perform set_config('request.jwt.claims',json_build_object('sub',p_user,'role','authenticated')::text,true);
  perform set_config('role','authenticated',true);
  begin
    execute p_sql into v_result;
    perform set_config('role',v_role,true);
    return coalesce(v_result,'');
  exception when others then
    v_result := 'ERROR: ' || sqlerrm;
    perform set_config('role',v_role,true);
    return v_result;
  end;
end;
$$;

do $test$
declare
  a uuid := 'eeeeeeee-0000-4000-8000-000000000001';
  u1 uuid := 'eeeeeeee-0000-4000-8000-000000000002';
  u2 uuid := 'eeeeeeee-0000-4000-8000-000000000003';
  u3 uuid := 'eeeeeeee-0000-4000-8000-000000000004';
  u4 uuid := 'eeeeeeee-0000-4000-8000-000000000005';
  d date := (now() at time zone 'Europe/Istanbul')::date;
  local_time time := (now() at time zone 'Europe/Istanbul')::time;
  s text; plan_one uuid; pack uuid; unlimited uuid; dropin uuid;
  m1 uuid; m2 uuid; m3 uuid; m4 uuid; c1 uuid; c2 uuid; c3 uuid;
  b1 uuid; b2 uuid; w1 uuid; qr text; before_end date; c4 uuid; n int;
begin
  if local_time < '00:40' or local_time > '22:30' then
    raise exception 'Run this test between 00:40 and 22:30 Istanbul time';
  end if;
  insert into auth.users (id,email,aud,role)
    select x,'membership_test_' || right(x::text,2) || '@members.flexpass','authenticated','authenticated'
    from unnest(array[a,u1,u2,u3,u4]) x;
  insert into public.profiles (id,username,full_name,role) values
    (a,'membership_a','Membership Admin','admin'),
    (u1,'membership_u1','Test Instructor','instructor'),
    (u2,'membership_u2','Member Two','member'),
    (u3,'membership_u3','Member Three','member'),
    (u4,'membership_u4','Member Four','member');
  update public.settings set location_check=false, checkin_closes_min_after=10, checkin_opens_min_before=30, on_time_min_before=5,
    penalties_start_at=now() - interval '2 days';
  select id into pack from public.membership_plans where name='8-Class Pack';
  select id into unlimited from public.membership_plans where name='Monthly Unlimited';
  select id into dropin from public.membership_plans where name='Drop-in';
  perform pg_temp.check_true(pack is not null and unlimited is not null and dropin is not null,'seed plans');
  insert into public.classes (name,instructor_id,class_date,start_time,end_time,capacity)
    values ('Test Class',u1,d+2,'12:00','13:00',5) returning id into c1;
  s := pg_temp.call_as(u2,format('select public.request_booking(%L,''single'',%L)::text',c1,d+2));
  perform pg_temp.check_true(s like 'ERROR: %No active membership%','booking blocked without membership');
  s := pg_temp.call_as(u2,
    'select public.plan_save(null,''Test 1 Credit'',''pack'',30,1,100,5,true,99)::text');
  perform pg_temp.check_true(s like 'ERROR: %Admin only%','non-admin cannot save plans');
  plan_one := pg_temp.call_as(a,
    'select public.plan_save(null,''Test 1 Credit'',''pack'',30,1,100,5,true,99)::text')::uuid;
  m2 := pg_temp.call_as(a,format('select public.membership_assign(%L,%L,%L,100,''cash'')::text',u2,plan_one,d))::uuid;
  m3 := pg_temp.call_as(a,format('select public.membership_assign(%L,%L,%L,0,null)::text',u3,pack,d))::uuid;
  m4 := pg_temp.call_as(a,format('select public.membership_assign(%L,%L,%L,0,null)::text',u4,unlimited,d))::uuid;
  s := pg_temp.call_as(u2,format('select public.request_booking(%L,''single'',%L)::text',c1,d+2));
  perform pg_temp.check_true(s::jsonb->>'full'='false','pack booking allowed');
  b1 := (s::jsonb->>'id')::uuid;
  insert into public.classes (name,instructor_id,class_date,start_time,end_time,capacity)
    values ('Test Class',u1,d+3,'12:00','13:00',5) returning id into c2;
  s := pg_temp.call_as(u2,format('select public.request_booking(%L,''single'',%L)::text',c2,d+3));
  perform pg_temp.check_true(s like 'ERROR: %No credits available%','future booking reserves the only credit');
  -- Full flag and waitlist promotion after the approved booking is cancelled.
  insert into public.classes (name,instructor_id,class_date,start_time,end_time,capacity)
    values ('Test Class',u1,d+4,'12:00','13:00',1) returning id into c3;
  insert into public.bookings (class_id,member_id,booking_type,session_date,status)
    values (c3,u2,'single',d+4,'approved') returning id into b2;
  s := pg_temp.call_as(u3,format('select public.request_booking(%L,''single'',%L)::text',c3,d+4));
  perform pg_temp.check_true(s::jsonb->>'full'='true','full session returns flag');
  s := pg_temp.call_as(u3,format('select public.waitlist_join(%L,%L)::text',c3,d+4));
  w1 := (s::jsonb->>'id')::uuid;
  s := pg_temp.call_as(a,format('select public.cancel_booking(%L)::text',b2));
  perform pg_temp.check_true((select status from public.waitlist where id=w1)='promoted'
    and exists (select 1 from public.bookings where class_id=c3 and member_id=u3 and status='pending'),
    'waitlist promoted to pending booking');
  -- Freeze extends end date by inclusive frozen days.
  select end_date into before_end from public.memberships where id=m3;
  s := pg_temp.call_as(a,format('select 1::text from (select public.membership_freeze(%L,%L,%L)) q',m3,d+5,d+7));
  perform pg_temp.check_true(s='1' and (select end_date from public.memberships where id=m3)=before_end+3,
    'freeze extends end date');
  -- RLS: members read only their own membership and cannot write directly.
  s := pg_temp.call_as(u3,'select count(*)::text from public.memberships');
  perform pg_temp.check_true(s='1','member sees only own membership');
  s := pg_temp.call_as(u3,format('insert into public.payments (membership_id,member_id,amount,method) values (%L,%L,1,''cash'')',m3,u3));
  perform pg_temp.check_true(s like 'ERROR: %permission denied%','payments not directly writable');
  s := pg_temp.call_as(a,'select public.memberships_daily()::text');
  perform pg_temp.check_true(s like 'ERROR: %permission denied%','daily job not callable by clients');
  -- No-show uses one credit, once, even if the job runs again.
  insert into public.classes (name,instructor_id,class_date,start_time,end_time,capacity)
    values ('Test Class',u1,d,local_time-interval '40 minutes',local_time-interval '30 minutes',5) returning id into c4;
  insert into public.bookings (class_id,member_id,booking_type,session_date,status) values (c4,u3,'single',d,'approved');
  perform public.process_no_shows();
  perform public.process_no_shows();
  perform pg_temp.check_true((select credits_left from public.memberships where id=m3)=7
    and (select count(*) from public.penalties where member_id=u3 and class_id=c4 and penalty_type='no_show')=1,
    'no-show deducts exactly one credit');
  -- Check-in uses a separate drop-in membership and a live session.
  m1 := pg_temp.call_as(a,format('select public.membership_assign(%L,%L,%L,0,null)::text',u2,dropin,d))::uuid;
  insert into public.classes (name,instructor_id,class_date,start_time,end_time,capacity)
    values ('Test Class',u1,d,local_time+interval '5 minutes',local_time+interval '35 minutes',5);
  select code into qr from public.qr_settings;
  s := pg_temp.call_as(u2,format('select public.check_in(%L)::text',qr));
  perform pg_temp.check_true(s::jsonb->>'result'='ok','check-in succeeds');
  perform pg_temp.check_true((select credits_left from public.memberships where id=m1)=0
    and (select status from public.memberships where id=m1)='expired','check-in uses credit and expires at zero');
  -- An unlimited plan remains null-credit after a successful check-in.
  s := pg_temp.call_as(u4,format('select public.check_in(%L)::text',qr));
  perform pg_temp.check_true(s::jsonb->>'result'='ok'
    and (select credits_left from public.memberships where id=m4) is null,
    'unlimited plan never deducts');
  -- Daily job (service context: no JWT) expires memberships past their end date.
  perform set_config('request.jwt.claims','',true);
  update public.memberships set start_date=d-5, end_date=d-1 where id=m4;
  perform public.memberships_daily();
  perform pg_temp.check_true((select status from public.memberships where id=m4)='expired','daily job expires ended memberships');
  raise exception 'ROLLBACK MEMBERSHIP TEST: all assertions passed';
end;
$test$;
