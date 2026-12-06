-- Staff add a member directly to a class without waiting for approval.
-- Capacity, session date, and recurrence rules are the same as for member requests.
--   p_booking_type weekly applies only to weekly classes, starting with the next session.
--   p_booking_type = 'single'       → p_session_date is required (the class date for a single-session class)

create function public.add_member_to_class(p_class_id uuid, p_member_id uuid, p_booking_type text, p_session_date date default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_member public.profiles;
  v_class public.classes;
  v_start date;
  v_id uuid;
begin
  v_me := public.caller_profile();
  if v_me.role not in ('instructor', 'admin') then
    raise exception 'Instructor or administrator access is required.';
  end if;

  select * into v_member from public.profiles where id = p_member_id;
  if v_member.id is null or not v_member.active or v_member.role <> 'member' then
    raise exception 'Only active members can be added to a class.';
  end if;

  select * into v_class from public.classes where id = p_class_id for update;
  if v_class.id is null or not v_class.active then
    raise exception 'Class not found.';
  end if;

  -- If the member has a pending request for this class, decide it on the Approvals page.
  if exists (
    select 1 from public.bookings
    where class_id = p_class_id and member_id = p_member_id and status = 'pending'
      and (booking_type = 'weekly' or session_date = p_session_date)
  ) then
    raise exception '% already requested this class; approve the request on the Approvals page.', v_member.full_name;
  end if;

  if p_booking_type = 'single' then
    perform public.validate_session_date(v_class, p_session_date);
    if exists (
      select 1 from public.bookings
      where class_id = p_class_id and member_id = p_member_id and status = 'approved'
        and ((booking_type = 'weekly' and start_date <= p_session_date) or session_date = p_session_date)
    ) then
      raise exception '% is already booked for this class.', v_member.full_name;
    end if;
    if not public.has_capacity(p_class_id, 'single', p_session_date) then
      raise exception 'Class is full; % could not be added.', v_member.full_name;
    end if;
    insert into public.bookings (class_id, member_id, booking_type, session_date, status, decided_by, decided_at)
    values (p_class_id, p_member_id, 'single', p_session_date, 'approved', v_me.id, now())
    returning id into v_id;

  elsif p_booking_type = 'weekly' then
    if v_class.class_date is not null then
      raise exception 'This class is a single session; a weekly booking cannot be made.';
    end if;
    if exists (
      select 1 from public.bookings
      where class_id = p_class_id and member_id = p_member_id and booking_type = 'weekly' and status = 'approved'
    ) then
      raise exception '% already has a weekly booking for this class.', v_member.full_name;
    end if;
    v_start := public.next_session_date(v_class.weekday, v_class.start_time);
    if not public.has_capacity(p_class_id, 'weekly', v_start) then
      raise exception 'Class is full; % could not be added.', v_member.full_name;
    end if;
    insert into public.bookings (class_id, member_id, booking_type, start_date, status, decided_by, decided_at)
    values (p_class_id, p_member_id, 'weekly', v_start, 'approved', v_me.id, now())
    returning id into v_id;
    -- A weekly booking supersedes future single bookings.
    update public.bookings
    set status = 'cancelled', cancelled_by = v_me.id, cancelled_at = now()
    where class_id = p_class_id and member_id = p_member_id and booking_type = 'single'
      and status in ('pending', 'approved') and session_date >= v_start;

  else
    raise exception 'Invalid booking type.';
  end if;

  return v_id;
end;
$$;

revoke all on function public.add_member_to_class(uuid, uuid, text, date) from public, anon, authenticated;
grant execute on function public.add_member_to_class(uuid, uuid, text, date) to authenticated;
