-- One-off classes
--   Null class_date means a weekly class on its weekday.
--   A class_date means a single session; weekday is calculated from that date.
-- A single-session class can only be booked for its date, never weekly.

alter table public.classes add column class_date date;
grant insert (class_date), update (class_date) on public.classes to authenticated;

-- Fill weekday from class_date; a new or changed date cannot be in the past.
create function public.set_class_date()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.class_date is not null then
    if (tg_op = 'INSERT' or new.class_date is distinct from old.class_date)
       and new.class_date < (now() at time zone 'Europe/Istanbul')::date then
      raise exception 'The date of a single-session class cannot be in the past.';
    end if;
    new.weekday := extract(isodow from new.class_date)::smallint;
  end if;
  return new;
end;
$$;

create trigger classes_set_date
  before insert or update of class_date, weekday on public.classes
  for each row execute function public.set_class_date();

revoke all on function public.set_class_date() from public, anon, authenticated;

-- Cancel open bookings that no longer match after a class changes.
create or replace function public.class_changed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.active and not new.active then
    update public.bookings
    set status = 'cancelled', cancelled_by = auth.uid(), cancelled_at = now()
    where class_id = new.id and status in ('pending', 'approved');
    return new;
  end if;

  if new.weekday <> old.weekday or new.class_date is distinct from old.class_date then
    -- Future single bookings that do not match the new schedule.
    update public.bookings
    set status = 'cancelled', cancelled_by = auth.uid(), cancelled_at = now()
    where class_id = new.id and booking_type = 'single' and status in ('pending', 'approved')
      and session_date >= (now() at time zone 'Europe/Istanbul')::date
      and (extract(isodow from session_date)::int <> new.weekday or (new.class_date is not null and session_date <> new.class_date));
    -- Weekly bookings when a class becomes a single session.
    if new.class_date is not null then
      update public.bookings
      set status = 'cancelled', cancelled_by = auth.uid(), cancelled_at = now()
      where class_id = new.id and booking_type = 'weekly' and status in ('pending', 'approved');
    end if;
  end if;
  return new;
end;
$$;

-- Session date must match the class; a single-session class allows only its own date.
create or replace function public.validate_session_date(p_class public.classes, p_session_date date)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if p_session_date is null or extract(isodow from p_session_date)::int <> p_class.weekday
     or (p_class.class_date is not null and p_session_date <> p_class.class_date) then
    raise exception 'This class does not run on that date.';
  end if;
  if public.session_starts_at(p_session_date, p_class.start_time) <= now() then
    raise exception 'This class has already started.';
  end if;
  if p_session_date > (now() at time zone 'Europe/Istanbul')::date + 62 then
    raise exception 'Bookings can be made at most two months ahead.';
  end if;
end;
$$;

-- Attendance date must match the class.
create or replace function public.attendance_check()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.classes
    where id = new.class_id
      and weekday = extract(isodow from new.session_date)::int
      and (class_date is null or class_date = new.session_date)
  ) then
    raise exception 'This class does not run on that date.';
  end if;
  return new;
end;
$$;

-- Booking request: a single-session class cannot have weekly bookings.
create or replace function public.request_booking(p_class_id uuid, p_booking_type text, p_session_date date default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_class public.classes;
  v_id uuid;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'member' then
    raise exception 'Only members can book classes.';
  end if;

  select * into v_class from public.classes where id = p_class_id for update;
  if v_class.id is null or not v_class.active then
    raise exception 'Class not found.';
  end if;

  if p_booking_type = 'single' then
    perform public.validate_session_date(v_class, p_session_date);
    if exists (
      select 1 from public.bookings
      where class_id = p_class_id and member_id = v_me.id and status in ('pending', 'approved')
        and (booking_type = 'weekly' or session_date = p_session_date)
    ) then
      raise exception 'You already have a booking or pending request for this class.';
    end if;
    if not public.has_capacity(p_class_id, 'single', p_session_date) then
      raise exception 'Class is full.';
    end if;
    insert into public.bookings (class_id, member_id, booking_type, session_date)
    values (p_class_id, v_me.id, 'single', p_session_date)
    returning id into v_id;

  elsif p_booking_type = 'weekly' then
    if v_class.class_date is not null then
      raise exception 'This class is a single session; you can book only its date.';
    end if;
    if exists (
      select 1 from public.bookings
      where class_id = p_class_id and member_id = v_me.id and booking_type = 'weekly' and status in ('pending', 'approved')
    ) then
      raise exception 'You already have a weekly booking or pending request for this class.';
    end if;
    if not public.has_capacity(p_class_id, 'weekly', public.next_session_date(v_class.weekday, v_class.start_time)) then
      raise exception 'Class is full.';
    end if;
    insert into public.bookings (class_id, member_id, booking_type)
    values (p_class_id, v_me.id, 'weekly')
    returning id into v_id;

  else
    raise exception 'Invalid booking type.';
  end if;

  return v_id;
end;
$$;

-- When approving a weekly booking, verify that the class is still weekly.
create or replace function public.decide_booking(p_booking_id uuid, p_approve boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_class_id uuid;
  v_class public.classes;
  v_booking public.bookings;
  v_start date;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;

  select class_id into v_class_id from public.bookings where id = p_booking_id;
  if v_class_id is null then
    raise exception 'Request not found.';
  end if;
  select * into v_class from public.classes where id = v_class_id for update;
  select * into v_booking from public.bookings where id = p_booking_id for update;

  if v_booking.status <> 'pending' then
    raise exception 'This request has already been decided.';
  end if;

  if not p_approve then
    update public.bookings
    set status = 'rejected', decided_by = v_me.id, decided_at = now()
    where id = p_booking_id;
    return;
  end if;

  if not v_class.active then
    raise exception 'This class is no longer active.';
  end if;

  if v_booking.booking_type = 'single' then
    if public.session_starts_at(v_booking.session_date, v_class.start_time) <= now() then
      raise exception 'This class has already started.';
    end if;
    if not public.has_capacity(v_class.id, 'single', v_booking.session_date) then
      raise exception 'Session full; this request cannot be approved.';
    end if;
    update public.bookings
    set status = 'approved', decided_by = v_me.id, decided_at = now()
    where id = p_booking_id;
  else
    if v_class.class_date is not null then
      raise exception 'This class is a single session; a weekly booking cannot be approved.';
    end if;
    v_start := public.next_session_date(v_class.weekday, v_class.start_time);
    if not public.has_capacity(v_class.id, 'weekly', v_start) then
      raise exception 'Session full; this request cannot be approved.';
    end if;
    update public.bookings
    set status = 'approved', start_date = v_start, decided_by = v_me.id, decided_at = now()
    where id = p_booking_id;
    update public.bookings
    set status = 'cancelled', cancelled_by = v_me.id, cancelled_at = now()
    where class_id = v_class.id and member_id = v_booking.member_id and booking_type = 'single'
      and status in ('pending', 'approved') and session_date >= v_start;
  end if;
end;
$$;

-- Session list includes a single-session class only on its own date, with a one_off column.
drop function public.session_list(date, date);
create function public.session_list(p_start_date date, p_end_date date)
returns table (
  class_id uuid,
  class_name text,
  instructor_id uuid,
  instructor_name text,
  session_date date,
  start_time time,
  end_time time,
  capacity int,
  occupancy int,
  starts_at timestamptz,
  cancel_deadline_at timestamptz,
  booking_id uuid,
  booking_type text,
  booking_status text,
  cannot_attend boolean,
  one_off boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
begin
  v_me := public.caller_profile();
  if p_end_date < p_start_date or p_end_date - p_start_date > 62 then
    raise exception 'Invalid session date range.';
  end if;

  return query
  select
    d.id, d.name, d.instructor_id, h.full_name, g.t::date, d.start_time, d.end_time, d.capacity,
    public.session_occupancy(d.id, g.t::date),
    public.session_starts_at(g.t::date, d.start_time),
    public.cancellation_deadline_at(g.t::date),
    k.id, k.booking_type, k.status,
    (k.id is not null and exists (select 1 from public.booking_exceptions i where i.booking_id = k.id and i.session_date = g.t::date)),
    d.class_date is not null
  from generate_series(p_start_date::timestamp, p_end_date::timestamp, interval '1 day') g(t)
  join public.classes d
    on d.active and d.weekday = extract(isodow from g.t)::int and (d.class_date is null or d.class_date = g.t::date)
  join public.profiles h on h.id = d.instructor_id
  left join lateral (
    select k2.* from public.bookings k2
    where k2.class_id = d.id and k2.member_id = v_me.id and k2.status in ('pending', 'approved')
      and (
        (k2.booking_type = 'single' and k2.session_date = g.t::date)
        or (k2.booking_type = 'weekly' and (k2.status = 'pending' or k2.start_date <= g.t::date))
      )
    order by (k2.status = 'approved') desc, (k2.booking_type = 'single') desc
    limit 1
  ) k on true
  order by g.t, d.start_time;
end;
$$;

revoke all on function public.session_list(date, date) from public, anon, authenticated;
grant execute on function public.session_list(date, date) to authenticated;
