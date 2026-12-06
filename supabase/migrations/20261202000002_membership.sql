-- FlexPass memberships. All client writes use SECURITY DEFINER RPCs.
create table public.membership_plans (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(trim(name)) between 1 and 100),
  kind text not null check (kind in ('unlimited', 'pack', 'drop_in')),
  duration_days int not null check (duration_days > 0),
  credits int,
  price numeric(10,2) not null check (price >= 0),
  max_freeze_days int not null default 0 check (max_freeze_days >= 0),
  active boolean not null default true,
  sort int not null default 100,
  created_at timestamptz not null default now(),
  constraint membership_plans_credits_check check (
    (kind = 'unlimited' and credits is null) or
    (kind = 'pack' and credits is not null and credits > 0) or
    (kind = 'drop_in' and credits is not null and credits = 1))
);
create index membership_plans_active_sort_idx on public.membership_plans (active, sort, name);

create table public.memberships (
  id uuid primary key default gen_random_uuid(),
  member_id uuid not null references public.profiles (id) on delete cascade,
  plan_id uuid not null references public.membership_plans (id),
  start_date date not null,
  end_date date not null,
  credits_left int check (credits_left is null or credits_left >= 0),
  status text not null default 'active' check (status in ('active', 'frozen', 'expired', 'cancelled')),
  frozen_from date,
  frozen_until date,
  created_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint membership_dates_check check (end_date >= start_date),
  constraint membership_freeze_dates_check check (
    (frozen_from is null and frozen_until is null) or
    (frozen_from is not null and frozen_until is not null and frozen_until >= frozen_from))
);
create unique index memberships_one_current_idx on public.memberships (member_id)
  where status in ('active', 'frozen');
create index memberships_member_dates_idx on public.memberships (member_id, end_date desc);
create index memberships_status_end_idx on public.memberships (status, end_date);
create function public.membership_touch()
returns trigger language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end;
$$;
create trigger memberships_updated_at before update on public.memberships
  for each row execute function public.membership_touch();
revoke all on function public.membership_touch() from public, anon, authenticated;

create table public.payments (
  id uuid primary key default gen_random_uuid(),
  membership_id uuid not null references public.memberships (id) on delete cascade,
  member_id uuid not null references public.profiles (id) on delete cascade,
  amount numeric(10,2) not null check (amount > 0),
  method text not null check (method in ('cash', 'card', 'transfer')),
  paid_at timestamptz not null default now(),
  note text,
  recorded_by uuid references public.profiles (id) on delete set null
);
create index payments_member_paid_idx on public.payments (member_id, paid_at desc);
create index payments_membership_idx on public.payments (membership_id);

create table public.waitlist (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null references public.classes (id) on delete cascade,
  session_date date not null,
  member_id uuid not null references public.profiles (id) on delete cascade,
  position int not null check (position > 0),
  created_at timestamptz not null default now(),
  status text not null default 'waiting' check (status in ('waiting', 'promoted', 'removed'))
);
create unique index waitlist_one_waiting_idx on public.waitlist (class_id, session_date, member_id)
  where status = 'waiting';
create index waitlist_queue_idx on public.waitlist (class_id, session_date, position, created_at)
  where status = 'waiting';

alter table public.membership_plans enable row level security;
alter table public.memberships enable row level security;
alter table public.payments enable row level security;
alter table public.waitlist enable row level security;
revoke all on public.membership_plans, public.memberships, public.payments, public.waitlist from public, anon, authenticated;
grant select on public.membership_plans, public.memberships, public.payments, public.waitlist to authenticated;
create policy membership_plans_read on public.membership_plans for select to authenticated
  using (active or (select public.is_instructor_or_admin()));
create policy memberships_read on public.memberships for select to authenticated
  using (member_id = (select auth.uid()) or (select public.is_instructor_or_admin()));
create policy payments_read on public.payments for select to authenticated
  using (member_id = (select auth.uid()) or (select public.is_admin()));
create policy waitlist_read on public.waitlist for select to authenticated
  using (member_id = (select auth.uid()) or (select public.is_admin()));

insert into public.membership_plans (name, kind, duration_days, credits, price, max_freeze_days, sort) values
  ('Monthly Unlimited', 'unlimited', 30, null, 1500.00, 0, 10),
  ('8-Class Pack', 'pack', 60, 8, 1200.00, 14, 20),
  ('Drop-in', 'drop_in', 1, 1, 200.00, 0, 30),
  ('Campus Club Semester', 'unlimited', 120, null, 0.00, 0, 40);

-- Count each future session only once. A weekly registration reserves its next
-- session; later weekly sessions are checked as they come due.
create function public.membership_reserved(p_member uuid, p_end date)
returns int language sql stable security definer set search_path = '' as $$
  with upcoming as (
    select k.class_id, k.session_date
    from public.bookings k
    join public.classes d on d.id = k.class_id
    where k.member_id = p_member and k.status in ('pending', 'approved')
      and k.booking_type = 'single' and k.session_date between (now() at time zone 'Europe/Istanbul')::date and p_end
      and public.session_starts_at(k.session_date, d.start_time) > now()
    union
    select k.class_id, public.next_session_date(d.weekday, d.start_time)
    from public.bookings k
    join public.classes d on d.id = k.class_id
    where k.member_id = p_member and k.status in ('pending', 'approved') and k.booking_type = 'weekly'
      and public.next_session_date(d.weekday, d.start_time) <= p_end
      and (k.start_date is null or k.start_date <= public.next_session_date(d.weekday, d.start_time))
  )
  select count(*)::int from upcoming u
  where not exists (select 1 from public.attendance y where y.member_id = p_member and y.class_id = u.class_id and y.session_date = u.session_date)
    and not exists (select 1 from public.booking_exceptions i
      join public.bookings k on k.id = i.booking_id
      where k.member_id = p_member and k.class_id = u.class_id and i.session_date = u.session_date);
$$;

create function public.membership_credit_use(p_member uuid, p_session_date date)
returns void language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_left int;
begin
  select m.id into v_id from public.memberships m
  join public.membership_plans p on p.id = m.plan_id
  where m.member_id = p_member and p_session_date between m.start_date and m.end_date
    and m.status in ('active', 'frozen', 'expired') and p.kind in ('pack', 'drop_in')
  order by m.created_at desc limit 1 for update of m;
  if v_id is null then return; end if;
  update public.memberships set credits_left = greatest(credits_left - 1, 0)
    where id = v_id returning credits_left into v_left;
  if v_left = 0 then
    update public.memberships set status = 'expired' where id = v_id and status in ('active', 'frozen');
    if found then
      perform public.send_notification(array[p_member], 'membership_expired', 'Membership expired',
        'Your class credits have been used. Choose a new plan to continue booking.', '/my-membership.html');
    end if;
  end if;
end;
$$;

create function public.waitlist_promote(p_class_id uuid, p_session_date date)
returns void language plpgsql security definer set search_path = '' as $$
declare w public.waitlist; m public.memberships; d public.classes;
begin
  select * into d from public.classes where id = p_class_id for update;
  if d.id is null or not d.active or d.capacity = 0
     or public.session_starts_at(p_session_date, d.start_time) <= now()
     or not public.has_capacity(p_class_id, 'single', p_session_date) then return; end if;
  for w in select * from public.waitlist where class_id = p_class_id and session_date = p_session_date and status = 'waiting'
    order by position, created_at, id for update
  loop
    if not exists (select 1 from public.profiles where id = w.member_id and role = 'member' and active) then
      update public.waitlist set status = 'removed' where id = w.id; continue;
    end if;
    select * into m from public.memberships where member_id = w.member_id and status = 'active'
      and p_session_date between start_date and end_date for update;
    if m.id is null or p_session_date between m.frozen_from and m.frozen_until
      or (m.credits_left is not null and m.credits_left <= public.membership_reserved(w.member_id, m.end_date)) then
      update public.waitlist set status = 'removed' where id = w.id; continue;
    end if;
    if exists (select 1 from public.bookings where class_id = p_class_id and member_id = w.member_id
      and status in ('pending', 'approved') and (booking_type = 'weekly' or session_date = p_session_date)) then
      update public.waitlist set status = 'removed' where id = w.id; continue;
    end if;
    insert into public.bookings (class_id, member_id, booking_type, session_date) values (p_class_id, w.member_id, 'single', p_session_date);
    update public.waitlist set status = 'promoted' where id = w.id;
    perform public.send_notification(array[w.member_id], 'waitlist_promoted', 'A place opened up',
      'A place opened in ' || d.name || ' on ' || p_session_date::text || '. Your booking request is awaiting approval.', '/my-booking-status.html');
    exit;
  end loop;
end;
$$;

create function public.plan_save(p_id uuid, p_name text, p_kind text, p_duration_days int,
  p_credits int, p_price numeric, p_max_freeze_days int, p_active boolean, p_sort int)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_name text := trim(coalesce(p_name, ''));
begin
  if not public.is_admin() then raise exception 'Admin only'; end if;
  if char_length(v_name) not between 1 and 100 or p_kind is null or p_kind not in ('unlimited','pack','drop_in')
     or p_duration_days is null or p_duration_days <= 0 or p_price is null or p_price < 0
     or p_max_freeze_days is null or p_max_freeze_days < 0 or p_active is null or p_sort is null
     or (p_kind = 'unlimited' and p_credits is not null)
     or (p_kind = 'pack' and coalesce(p_credits,0) <= 0)
     or (p_kind = 'drop_in' and p_credits is distinct from 1) then
    raise exception 'Invalid plan details';
  end if;
  if p_id is null then
    insert into public.membership_plans (name, kind, duration_days, credits, price, max_freeze_days, active, sort)
      values (v_name,p_kind,p_duration_days,p_credits,p_price,p_max_freeze_days,p_active,p_sort) returning id into v_id;
  else
    update public.membership_plans set name=v_name, kind=p_kind, duration_days=p_duration_days,
      credits=p_credits, price=p_price, max_freeze_days=p_max_freeze_days, active=p_active, sort=p_sort
      where id=p_id returning id into v_id;
    if v_id is null then raise exception 'Plan not found'; end if;
  end if;
  return v_id;
end;
$$;

create function public.membership_assign(p_member_id uuid, p_plan_id uuid, p_start_date date default null,
  p_payment_amount numeric default null, p_payment_method text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_plan public.membership_plans; v_id uuid; v_start date := coalesce(p_start_date,(now() at time zone 'Europe/Istanbul')::date);
begin
  if not public.is_admin() then raise exception 'Admin only'; end if;
  if not exists (select 1 from public.profiles where id=p_member_id and role='member' and active) then raise exception 'Active member not found'; end if;
  select * into v_plan from public.membership_plans where id=p_plan_id and active;
  if v_plan.id is null then raise exception 'Active plan not found'; end if;
  if p_payment_amount is not null and p_payment_amount < 0 then raise exception 'Invalid payment amount'; end if;
  if coalesce(p_payment_amount,0) > 0 and
     (p_payment_method is null or p_payment_method not in ('cash','card','transfer')) then
    raise exception 'Invalid payment method'; end if;
  perform 1 from public.profiles where id=p_member_id for update;
  update public.memberships set status='cancelled' where member_id=p_member_id and status in ('active','frozen');
  insert into public.memberships (member_id,plan_id,start_date,end_date,credits_left,created_by)
    values (p_member_id,p_plan_id,v_start,v_start+v_plan.duration_days-1,v_plan.credits,auth.uid()) returning id into v_id;
  if coalesce(p_payment_amount,0) > 0 then
    insert into public.payments (membership_id,member_id,amount,method,recorded_by)
      values (v_id,p_member_id,p_payment_amount,p_payment_method,auth.uid());
  end if;
  perform public.send_notification(array[p_member_id], 'membership_assigned', 'Membership assigned',
    'Your ' || v_plan.name || ' membership runs through ' || (v_start+v_plan.duration_days-1)::text || '.', '/my-membership.html');
  return v_id;
end;
$$;

create function public.payment_record(p_membership_id uuid, p_amount numeric, p_method text, p_note text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_member uuid; v_id uuid;
begin
  if not public.is_admin() then raise exception 'Admin only'; end if;
  if p_amount is null or p_amount <= 0 or p_method is null or p_method not in ('cash','card','transfer')
     or char_length(coalesce(p_note,'')) > 500 then raise exception 'Invalid payment details'; end if;
  select member_id into v_member from public.memberships where id=p_membership_id;
  if v_member is null then raise exception 'Membership not found'; end if;
  insert into public.payments (membership_id,member_id,amount,method,note,recorded_by)
    values (p_membership_id,v_member,p_amount,p_method,nullif(trim(p_note),''),auth.uid()) returning id into v_id;
  perform public.send_notification(array[v_member], 'payment_recorded', 'Payment recorded',
    'A payment of ' || p_amount::text || ' was recorded for your membership.', '/my-membership.html');
  return v_id;
end;
$$;

create function public.membership_freeze(p_membership_id uuid, p_from_date date, p_until_date date)
returns void language plpgsql security definer set search_path = '' as $$
declare m public.memberships; p public.membership_plans; v_today date := (now() at time zone 'Europe/Istanbul')::date; v_days int;
begin
  if not public.is_admin() then raise exception 'Admin only'; end if;
  select * into m from public.memberships where id=p_membership_id for update;
  if m.id is null or m.status <> 'active' then raise exception 'Active membership not found'; end if;
  if m.frozen_from is not null then raise exception 'A freeze is already scheduled'; end if;
  select * into p from public.membership_plans where id=m.plan_id;
  v_days := p_until_date - p_from_date + 1;
  if p_from_date is null or p_until_date is null or p_from_date < v_today
     or p_from_date > m.end_date or v_days < 1 or v_days > p.max_freeze_days then
    raise exception 'Invalid freeze dates';
  end if;
  update public.memberships set frozen_from=p_from_date, frozen_until=p_until_date,
    end_date=end_date+v_days, status=case when p_from_date<=v_today then 'frozen' else 'active' end
    where id=p_membership_id;
  perform public.send_notification(array[m.member_id], 'membership_frozen', 'Membership freeze scheduled',
    'Your membership freeze is scheduled from ' || p_from_date::text || ' through ' || p_until_date::text || '.', '/my-membership.html');
end;
$$;

create function public.membership_unfreeze(p_membership_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare m public.memberships; v_today date := (now() at time zone 'Europe/Istanbul')::date;
begin
  if not public.is_admin() then raise exception 'Admin only'; end if;
  select * into m from public.memberships where id=p_membership_id for update;
  if m.id is null or m.status not in ('active','frozen') or m.frozen_from is null then
    raise exception 'Scheduled freeze not found'; end if;
  update public.memberships set end_date=end_date-
      case when v_today <= frozen_from then frozen_until-frozen_from+1
           when v_today <= frozen_until then frozen_until-v_today+1 else 0 end,
      status='active', frozen_from=null, frozen_until=null where id=p_membership_id;
  perform public.send_notification(array[m.member_id], 'membership_unfrozen', 'Membership unfrozen',
    'Your membership is active again.', '/my-membership.html');
end;
$$;

create function public.membership_cancel(p_membership_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_member uuid;
begin
  if not public.is_admin() then raise exception 'Admin only'; end if;
  update public.memberships set status='cancelled' where id=p_membership_id and status in ('active','frozen')
    returning member_id into v_member;
  if v_member is null then raise exception 'Current membership not found'; end if;
  perform public.send_notification(array[v_member], 'membership_cancelled', 'Membership cancelled',
    'Your membership was cancelled. Contact the administrator if this is unexpected.', '/my-membership.html');
end;
$$;

create function public.my_membership()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_member uuid := auth.uid(); v_result jsonb;
begin
  if not exists (select 1 from public.profiles where id=v_member and role='member' and active) then
    raise exception 'Members only'; end if;
  select jsonb_build_object(
    'membership', to_jsonb(m), 'plan', to_jsonb(p),
    'reserved_upcoming', public.membership_reserved(v_member,m.end_date),
    'recent_payments', coalesce((select jsonb_agg(to_jsonb(x) order by x.paid_at desc)
      from (select * from public.payments where membership_id=m.id order by paid_at desc limit 10) x),'[]'::jsonb))
    into v_result
  from public.memberships m join public.membership_plans p on p.id=m.plan_id
  where m.member_id=v_member order by (m.status in ('active','frozen')) desc, m.created_at desc limit 1;
  return v_result;
end;
$$;

create function public.waitlist_join(p_class_id uuid, p_session_date date)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_me public.profiles; d public.classes; m public.memberships; v_id uuid; v_position int;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'member' then raise exception 'Members only'; end if;
  select * into d from public.classes where id=p_class_id for update;
  if d.id is null or not d.active then raise exception 'Class not found'; end if;
  if d.capacity = 0 then raise exception 'Member booking is closed for this class'; end if;
  if not public.is_class_date_valid(d,p_session_date) or public.session_starts_at(p_session_date,d.start_time)<=now() then
    raise exception 'Invalid session date'; end if;
  select * into m from public.memberships where member_id=v_me.id and status='active'
    and p_session_date between start_date and end_date for update;
  if m.id is null then raise exception 'No active membership for this date'; end if;
  if p_session_date between m.frozen_from and m.frozen_until then raise exception 'Membership is frozen for this date'; end if;
  if m.credits_left is not null and m.credits_left <= public.membership_reserved(v_me.id,m.end_date) then
    raise exception 'No credits available after future reservations'; end if;
  if public.has_capacity(p_class_id,'single',p_session_date) then raise exception 'Session has room; request a booking instead'; end if;
  if exists (select 1 from public.bookings where class_id=p_class_id and member_id=v_me.id
    and status in ('pending','approved') and (booking_type='weekly' or session_date=p_session_date)) then
    raise exception 'You already have a booking or pending request'; end if;
  if exists (select 1 from public.waitlist where class_id=p_class_id and session_date=p_session_date and member_id=v_me.id and status='waiting') then
    raise exception 'Already on the waitlist'; end if;
  select coalesce(max(position),0)+1 into v_position from public.waitlist where class_id=p_class_id and session_date=p_session_date;
  insert into public.waitlist (class_id,session_date,member_id,position) values (p_class_id,p_session_date,v_me.id,v_position)
    returning id into v_id;
  return jsonb_build_object('id',v_id,'position',v_position,'status','waiting');
end;
$$;

create function public.waitlist_leave(p_class_id uuid, p_session_date date)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_me public.profiles;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'member' then raise exception 'Members only'; end if;
  update public.waitlist set status='removed' where class_id=p_class_id and session_date=p_session_date
    and member_id=v_me.id and status='waiting';
  return found;
end;
$$;

create function public.dashboard_stats()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_today date := (now() at time zone 'Europe/Istanbul')::date;
begin
  if not public.is_admin() then raise exception 'Admin only'; end if;
  return jsonb_build_object(
    'active_members',(select count(*) from public.memberships where status='active' and v_today between start_date and end_date),
    'frozen',(select count(*) from public.memberships where status='frozen'),
    'expiring_7d',(select count(*) from public.memberships where status in ('active','frozen') and end_date between v_today and v_today+7),
    'revenue_this_month',(select coalesce(sum(amount),0) from public.payments
      where paid_at >= (date_trunc('month',now() at time zone 'Europe/Istanbul') at time zone 'Europe/Istanbul')
        and paid_at < ((date_trunc('month',now() at time zone 'Europe/Istanbul')+interval '1 month') at time zone 'Europe/Istanbul')),
    'checkins_today',(select count(*) from public.attendance where session_date=v_today),
    'bookings_today',(select count(*) from public.bookings k join public.classes d on d.id=k.class_id
      where k.status='approved' and ((k.booking_type='single' and k.session_date=v_today) or
        (k.booking_type='weekly' and k.start_date<=v_today and d.weekday=extract(isodow from v_today)::int
          and not exists (select 1 from public.booking_exceptions i where i.booking_id=k.id and i.session_date=v_today)))),
    'waitlist_count',(select count(*) from public.waitlist where status='waiting'),
    'plan_breakdown',(select coalesce(jsonb_agg(jsonb_build_object('plan',p.name,'count',x.n) order by p.sort,p.name),'[]'::jsonb)
      from public.membership_plans p join
        (select plan_id,count(*) n from public.memberships where status in ('active','frozen') group by plan_id) x on x.plan_id=p.id)
  );
end;
$$;

create function public.memberships_daily()
returns void language plpgsql security definer set search_path = '' as $$
declare v_today date := (now() at time zone 'Europe/Istanbul')::date; m public.memberships;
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
    if not exists (select 1 from public.notifications where recipient_id=m.member_id and type='membership_expiring'
      and body like '%' || m.id::text || '%') then
      perform public.send_notification(array[m.member_id],'membership_expiring','Membership ending soon',
        'Your membership ends on ' || m.end_date::text || '. Membership ID: ' || m.id::text,
        '/my-membership.html');
    end if;
  end loop;
end;
$$;

select cron.schedule('flexpass-memberships-daily', '5 21 * * *', 'select public.memberships_daily()');

-- Booking request now returns a structured result. The existing frontend only
-- tests RPC errors; the new UI can inspect full and offer waitlist_join.
drop function public.request_booking(uuid, text, date);
create function public.request_booking(p_class_id uuid, p_booking_type text, p_session_date date default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_me public.profiles; d public.classes; m public.memberships;
  v_date date; v_id uuid;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'member' then raise exception 'Members only'; end if;
  select * into d from public.classes where id=p_class_id for update;
  if d.id is null or not d.active then raise exception 'Class not found'; end if;
  if d.capacity=0 then raise exception 'Member booking is closed for this class'; end if;
  if p_booking_type='single' then
    if not public.is_class_date_valid(d,p_session_date) or public.session_starts_at(p_session_date,d.start_time)<=now()
       or p_session_date>(now() at time zone 'Europe/Istanbul')::date+62 then raise exception 'Invalid session date'; end if;
    v_date := p_session_date;
  elsif p_booking_type='weekly' then
    if d.class_date is not null then raise exception 'This class is a single session'; end if;
    v_date := public.next_session_date(d.weekday,d.start_time);
  else raise exception 'Invalid booking type'; end if;
  select * into m from public.memberships where member_id=v_me.id and status='active'
    and v_date between start_date and end_date for update;
  if m.id is null then raise exception 'No active membership for this date'; end if;
  if v_date between m.frozen_from and m.frozen_until then raise exception 'Membership is frozen for this date'; end if;
  if m.credits_left is not null and m.credits_left <= public.membership_reserved(v_me.id,m.end_date) then
    raise exception 'No credits available after future reservations'; end if;
  if exists (select 1 from public.bookings where class_id=p_class_id and member_id=v_me.id
    and status in ('pending','approved')
    and (booking_type='weekly' or (p_booking_type='single' and session_date=v_date))) then
    raise exception 'You already have a booking or pending request'; end if;
  if not public.has_capacity(p_class_id,p_booking_type,v_date) then
    return jsonb_build_object('id',null,'full',true,'message','Session full. You can join the waitlist.');
  end if;
  -- The bookings trigger sends the staff notification.
  insert into public.bookings (class_id,member_id,booking_type,session_date)
    values (p_class_id,v_me.id,p_booking_type,case when p_booking_type='single' then v_date else null end) returning id into v_id;
  return jsonb_build_object('id',v_id,'full',false,'message','Booking request sent.');
end;
$$;

create or replace function public.decide_booking(p_booking_id uuid, p_approve boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare v_me public.profiles; d public.classes; k public.bookings; v_start date;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor','admin') then raise exception 'Instructor or admin only'; end if;
  select d0.* into d from public.classes d0
    join public.bookings k0 on k0.class_id=d0.id where k0.id=p_booking_id for update of d0;
  select * into k from public.bookings where id=p_booking_id for update;
  if k.id is null then raise exception 'Booking request not found'; end if;
  if k.status<>'pending' then raise exception 'Booking request already decided'; end if;
  if not p_approve then
    update public.bookings set status='rejected',decided_by=v_me.id,decided_at=now() where id=p_booking_id;
    if k.booking_type='single' then
      perform public.waitlist_promote(k.class_id,k.session_date);
    else
      for v_start in select distinct session_date from public.waitlist
        where class_id=k.class_id and status='waiting' and session_date>=(now() at time zone 'Europe/Istanbul')::date
      loop
        perform public.waitlist_promote(k.class_id,v_start);
      end loop;
    end if;
    return;
  end if;
  if not d.active then raise exception 'Class is no longer active'; end if;
  if k.booking_type='single' then
    if public.session_starts_at(k.session_date,d.start_time)<=now() then raise exception 'Session has already started'; end if;
    if d.capacity>0 and not public.has_capacity(d.id,'single',k.session_date) then raise exception 'Session full'; end if;
    update public.bookings set status='approved',decided_by=v_me.id,decided_at=now() where id=p_booking_id;
  else
    if d.class_date is not null then raise exception 'Weekly booking cannot be approved for a single session'; end if;
    v_start := public.next_session_date(d.weekday,d.start_time);
    if d.capacity>0 and not public.has_capacity(d.id,'weekly',v_start) then raise exception 'Session full'; end if;
    update public.bookings set status='approved',start_date=v_start,
      decided_by=v_me.id,decided_at=now() where id=p_booking_id;
    update public.bookings set status='cancelled',cancelled_by=v_me.id,cancelled_at=now()
      where class_id=d.id and member_id=k.member_id and booking_type='single' and status in ('pending','approved') and session_date>=v_start;
  end if;
end;
$$;

create or replace function public.cancel_booking(p_booking_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_me public.profiles; k public.bookings; d public.classes;
  v_date date; v_penalty public.penalty_types; v_staff boolean;
begin
  v_me := public.caller_profile(); v_staff := v_me.role in ('instructor','admin');
  -- Lock order matches decide_booking: class first, then booking.
  perform 1 from public.classes where id=(select class_id from public.bookings where id=p_booking_id) for update;
  select * into k from public.bookings where id=p_booking_id for update;
  if k.id is null or (k.member_id<>v_me.id and not v_staff) then raise exception 'Booking not found'; end if;
  if k.status not in ('pending','approved') then raise exception 'Booking already closed'; end if;
  if k.status='approved' and k.booking_type='single' and not v_staff then
    raise exception 'Send a cancellation request for an approved single-session booking'; end if;
  update public.bookings set status='cancelled',cancelled_by=v_me.id,cancelled_at=now() where id=p_booking_id;
  update public.cancellation_requests set status='withdrawn' where booking_id=p_booking_id and status='pending';
  if k.status='approved' and k.booking_type='weekly' and k.member_id=v_me.id then
    select * into d from public.classes where id=k.class_id;
    if d.active and d.class_date is null then
      v_date := public.next_session_date(d.weekday,d.start_time);
      if v_date>=k.start_date and now()>public.cancellation_deadline_at(v_date)
        and not exists (select 1 from public.booking_exceptions where booking_id=k.id and session_date=v_date) then
        v_penalty := public.get_penalty_type('late_cancellation');
        if v_penalty.points>0 then
          insert into public.penalties (member_id,class_id,session_date,penalty_type,points,sanction)
            values (v_me.id,k.class_id,v_date,v_penalty.code,v_penalty.points,v_penalty.sanction)
            on conflict (class_id,session_date,member_id) do nothing;
        end if;
      end if;
    end if;
  end if;
  if k.booking_type='single' then
    perform public.waitlist_promote(k.class_id,k.session_date);
  elsif k.booking_type='weekly' then
    for v_date in select distinct session_date from public.waitlist
      where class_id=k.class_id and status='waiting' and session_date>=(now() at time zone 'Europe/Istanbul')::date
    loop
      perform public.waitlist_promote(k.class_id,v_date);
    end loop;
  end if;
  return k.status='approved' and k.member_id=v_me.id;
end;
$$;

create or replace function public.decide_cancellation_request(p_request_id uuid, p_approve boolean,
  p_note text default null, p_apply_penalty boolean default false)
returns void language plpgsql security definer set search_path = '' as $$
declare v_me public.profiles; t public.cancellation_requests; k public.bookings;
  v_penalty public.penalty_types; v_points smallint := 0; v_no_show boolean;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor','admin') then raise exception 'Instructor or admin only'; end if;
  select * into t from public.cancellation_requests where id=p_request_id for update;
  if t.id is null then raise exception 'Cancellation request not found'; end if;
  perform 1 from public.classes where id=t.class_id for update;
  if t.status<>'pending' then raise exception 'Cancellation request already decided'; end if;
  perform set_config('flexpass.silent','1',true);
  if p_approve then
    select * into k from public.bookings where id=t.booking_id for update;
    -- Evaluate before the penalty upsert below may overwrite a 'no_show' row (that would double-charge).
    v_no_show := exists (select 1 from public.attendance where member_id=t.member_id and class_id=t.class_id and session_date=t.session_date)
      or exists (select 1 from public.penalties where member_id=t.member_id and class_id=t.class_id and session_date=t.session_date and penalty_type='no_show');
    if k.booking_type='single' and k.status='approved' then
      update public.bookings set status='cancelled',cancelled_by=v_me.id,cancelled_at=now() where id=k.id;
    elsif k.booking_type='weekly' then
      insert into public.booking_exceptions (booking_id,session_date) values (k.id,t.session_date) on conflict do nothing;
    end if;
    if p_apply_penalty then
      v_penalty := public.get_penalty_type(case when t.deadline_passed then 'late_cancellation' else 'cancellation' end);
      v_points := v_penalty.points;
    end if;
    if v_points>0 then
      insert into public.penalties (member_id,class_id,session_date,penalty_type,points,sanction,added_by)
        values (t.member_id,t.class_id,t.session_date,v_penalty.code,v_penalty.points,v_penalty.sanction,v_me.id)
        on conflict (class_id,session_date,member_id) do update
          set penalty_type=excluded.penalty_type,points=excluded.points,sanction=excluded.sanction,status='active',
            excuse_note=null,decided_by=null,added_by=excluded.added_by;
    else
      update public.penalties set status='excused',
        excuse_note=left('Cancellation approved: ' || t.note,200),decided_by=v_me.id
        where class_id=t.class_id and session_date=t.session_date and member_id=t.member_id and status='active';
    end if;
    if t.deadline_passed and not v_no_show then
      perform public.membership_credit_use(t.member_id,t.session_date);
    end if;
  end if;
  -- Silence ends before the request update so its own trigger notifies the member.
  perform set_config('flexpass.silent','',true);
  update public.cancellation_requests set status=case when p_approve then 'approved' else 'rejected' end,
    decided_by=v_me.id,decided_at=now(),decision_note=nullif(left(trim(coalesce(p_note,'')),300),''),penalty_points=v_points
    where id=p_request_id;
  if p_approve then perform public.waitlist_promote(t.class_id,t.session_date); end if;
end;
$$;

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

create or replace function public.process_no_shows()
returns int language plpgsql security definer set search_path = '' as $$
declare a public.settings; v_type public.penalty_types; v_row record;
  v_count int := 0; v_today date := (now() at time zone 'Europe/Istanbul')::date;
begin
  select * into a from public.settings;
  v_type := public.get_penalty_type('no_show');
  -- Credit use is independent of the configured penalty points.
  for v_row in
    with sessions as (
      select d.id as class_id, g.t::date as session_date,
        public.session_starts_at(g.t::date,d.start_time) as starts_at
      from generate_series(
        greatest((a.penalties_start_at at time zone 'Europe/Istanbul')::date,v_today-60)::timestamp,
        v_today::timestamp,interval '1 day') g(t)
      join public.classes d on d.weekday=extract(isodow from g.t)::int
        and (d.class_date is null or d.class_date=g.t::date)
    ), inserted as (
      insert into public.penalties (member_id,class_id,session_date,penalty_type,points,sanction)
      select distinct k.member_id,s.class_id,s.session_date,'no_show',v_type.points,v_type.sanction
      from sessions s join public.bookings k on k.class_id=s.class_id
        and ((k.booking_type='single' and k.session_date=s.session_date) or
          (k.booking_type='weekly' and k.start_date<=s.session_date))
      join public.profiles p on p.id=k.member_id and p.active and p.role='member'
      where s.starts_at>=a.penalties_start_at
        and s.starts_at+make_interval(mins=>a.checkin_closes_min_after)<now()
        and (k.status='approved' or (k.status='cancelled' and k.decided_at is not null
          and k.cancelled_by=k.member_id and k.cancelled_at>=s.starts_at))
        and not exists (select 1 from public.booking_exceptions i where i.booking_id=k.id and i.session_date=s.session_date)
        and not exists (select 1 from public.attendance y where y.class_id=s.class_id and y.session_date=s.session_date and y.member_id=k.member_id)
      on conflict (class_id,session_date,member_id) do nothing
      returning member_id,session_date
    ) select * from inserted
  loop
    v_count := v_count+1;
    perform public.membership_credit_use(v_row.member_id,v_row.session_date);
  end loop;
  return v_count;
end;
$$;

-- Internal helpers are callable from SECURITY DEFINER functions, but not by clients.
revoke all on function public.membership_reserved(uuid,date), public.membership_credit_use(uuid,date),
  public.waitlist_promote(uuid,date), public.memberships_daily() from public, anon, authenticated;
revoke all on function public.plan_save(uuid,text,text,int,int,numeric,int,boolean,int),
  public.membership_assign(uuid,uuid,date,numeric,text), public.payment_record(uuid,numeric,text,text),
  public.membership_freeze(uuid,date,date), public.membership_unfreeze(uuid), public.membership_cancel(uuid),
  public.my_membership(), public.waitlist_join(uuid,date), public.waitlist_leave(uuid,date),
  public.dashboard_stats(), public.request_booking(uuid,text,date) from public, anon, authenticated;
grant execute on function public.plan_save(uuid,text,text,int,int,numeric,int,boolean,int),
  public.membership_assign(uuid,uuid,date,numeric,text), public.payment_record(uuid,numeric,text,text),
  public.membership_freeze(uuid,date,date), public.membership_unfreeze(uuid), public.membership_cancel(uuid),
  public.my_membership(), public.waitlist_join(uuid,date), public.waitlist_leave(uuid,date),
  public.dashboard_stats(), public.request_booking(uuid,text,date) to authenticated;
