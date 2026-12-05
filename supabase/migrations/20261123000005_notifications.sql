-- In-app notifications (🔔)
-- Only database triggers create notifications; users can read only their own
-- notifications and mark them as read.
--
-- Who receives what:
--   Staff receive booking requests, member cancellations or departures, and cannot-attend notices.
--   Administrators receive request withdrawals, undone cannot-attend notices, and password reset requests.
--   Members receive approval, rejection, addition, removal, and cancellation notices.

create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  recipient_id uuid not null references public.profiles (id) on delete cascade,
  type text not null,
  title text not null,
  body text not null,
  link text,
  booking_id uuid references public.bookings (id) on delete set null,
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);
create index notifications_recipient_idx on public.notifications (recipient_id, is_read, created_at desc);

alter table public.notifications enable row level security;
revoke all on public.notifications from anon, authenticated;
grant select on public.notifications to authenticated;
grant update (is_read) on public.notifications to authenticated;

create policy notifications_read on public.notifications for select to authenticated
  using (recipient_id = (select auth.uid()));
create policy notifications_update on public.notifications for update to authenticated
  using (recipient_id = (select auth.uid())) with check (recipient_id = (select auth.uid()));

-- ============================================================
-- HELPERS
-- ============================================================

-- '2026-11-25' → '25 November Wednesday'
create function public.format_date_long(p_date date)
returns text
language sql
immutable
set search_path = ''
as $$
  select extract(day from p_date)::int || ' ' ||
    (array['January','February','March','April','May','June','July','August','September','October','November','December'])[extract(month from p_date)::int]
    || ' ' ||
    (array['Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday'])[extract(isodow from p_date)::int];
$$;

-- Insert notifications, excluding the caller, and remove notifications older than 60 days.
create function public.send_notification(
  p_recipients uuid[], p_type text, p_title text, p_body text, p_link text, p_booking_id uuid default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.notifications (recipient_id, type, title, body, link, booking_id)
  select a, p_type, p_title, p_body, p_link, p_booking_id
  from unnest(p_recipients) a
  where a is not null and a is distinct from auth.uid();

  delete from public.notifications where created_at < now() - interval '60 days';
end;
$$;

-- Active administrators (and optionally active instructors)
create function public.staff_recipients(p_include_instructors boolean)
returns uuid[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(array_agg(id), '{}') from public.profiles
  where active and (role = 'admin' or (p_include_instructors and role = 'instructor'));
$$;

-- ============================================================
-- BOOKINGS TO NOTIFICATIONS
-- ============================================================
create function public.booking_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_member public.profiles;
  v_class public.classes;
  v_what text;
  v_who text;
  v_member_self boolean;
  PAGE_APPROVALS constant text := '/management/approvals.html';
  PAGE_MY_BOOKING_STATUS constant text := '/my-booking-status.html';
  PAGE_CLASS_MANAGEMENT constant text := '/management/classes.html';
begin
  if tg_op = 'UPDATE' and new.status = old.status then
    return new;
  end if;

  select * into v_member from public.profiles where id = new.member_id;
  select * into v_class from public.classes where id = new.class_id;
  v_what := v_class.name || ' · ' || case when new.booking_type = 'single' then public.format_date_long(new.session_date) else 'every week' end;
  v_who := v_member.full_name;
  v_member_self := auth.uid() = new.member_id;

  if tg_op = 'INSERT' then
    if new.status = 'pending' then
      perform public.send_notification(public.staff_recipients(true), 'booking_request',
        'New booking request', v_who || ', ' || v_what || ' requested a booking for ', PAGE_APPROVALS, new.id);
    elsif new.status = 'approved' then
      perform public.send_notification(array[new.member_id], 'added',
        'You were added to the class', v_what || ' class booking was added.', PAGE_MY_BOOKING_STATUS, new.id);
    end if;
    return new;
  end if;

  -- UPDATE: status changed.
  if old.status = 'pending' and new.status = 'approved' then
    perform public.send_notification(array[new.member_id], 'approved',
      'Your request was approved', v_what || ' booking was approved.', PAGE_MY_BOOKING_STATUS, new.id);

  elsif old.status = 'pending' and new.status = 'rejected' then
    perform public.send_notification(array[new.member_id], 'rejected',
      'Your request was rejected', v_what || ' request was rejected.', PAGE_MY_BOOKING_STATUS, new.id);

  elsif new.status = 'cancelled' then
    if v_member_self then
      if old.status = 'approved' then
        perform public.send_notification(public.staff_recipients(true), 'booking_cancelled',
          'Booking cancellation',
          v_who || ', ' || v_what || case when new.booking_type = 'weekly' then ' left the booking.' else ' cancelled the booking.' end,
          PAGE_CLASS_MANAGEMENT, new.id);
      else
        perform public.send_notification(public.staff_recipients(false), 'request_withdrawn',
          'Request withdrawn', v_who || ', ' || v_what || ' withdrew the request.', PAGE_APPROVALS, new.id);
      end if;
    elsif v_member.active and v_member.role = 'member' and not (
      -- Do not send a separate notice for single bookings superseded by weekly approval.
      new.booking_type = 'single' and exists (
        select 1 from public.bookings k
        where k.class_id = new.class_id and k.member_id = new.member_id and k.booking_type = 'weekly' and k.status = 'approved')
    ) then
      if not v_class.active then
        perform public.send_notification(array[new.member_id], 'cancelled',
          'Your booking was cancelled', v_what || ' booking was cancelled because the class was removed.', PAGE_MY_BOOKING_STATUS, new.id);
      elsif old.status = 'approved' then
        perform public.send_notification(array[new.member_id], 'removed',
          'You were removed from the class', v_what || ' class booking was removed.', PAGE_MY_BOOKING_STATUS, new.id);
      else
        perform public.send_notification(array[new.member_id], 'cancelled',
          'Your request was cancelled', v_what || ' request was cancelled.', PAGE_MY_BOOKING_STATUS, new.id);
      end if;
    end if;
  end if;
  return new;
end;
$$;

create trigger bookings_notification
  after insert or update of status on public.bookings
  for each row execute function public.booking_notification();

-- ============================================================
-- CANNOT ATTEND THIS WEEK TO NOTIFICATIONS
-- ============================================================
create function public.exception_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_booking public.bookings;
  v_member public.profiles;
  v_class public.classes;
  v_row public.booking_exceptions;
begin
  if tg_op = 'DELETE' then
    v_row := old;
  else
    v_row := new;
  end if;
  select * into v_booking from public.bookings where id = v_row.booking_id;
  if v_booking.id is null then
    return null;
  end if;
  select * into v_member from public.profiles where id = v_booking.member_id;
  select * into v_class from public.classes where id = v_booking.class_id;

  if tg_op = 'INSERT' then
    perform public.send_notification(public.staff_recipients(true), 'cannot_attend',
      'Cannot attend this week',
      v_member.full_name || ', ' || v_class.name || ' · ' || public.format_date_long(v_row.session_date) || ' class: reported that they cannot attend.',
      '/management/classes.html', v_booking.id);
  else
    perform public.send_notification(public.staff_recipients(false), 'cannot_attend_undone',
      'Attending again',
      v_member.full_name || ', ' || v_class.name || ' · ' || public.format_date_long(v_row.session_date) || ' withdrew the cannot-attend notice for ',
      '/management/classes.html', v_booking.id);
  end if;
  return null;
end;
$$;

create trigger booking_exceptions_notification
  after insert or delete on public.booking_exceptions
  for each row execute function public.exception_notification();

-- ============================================================
-- PASSWORD RESET REQUEST TO NOTIFICATIONS (administrators only)
-- ============================================================
create function public.password_request_notification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.send_notification(public.staff_recipients(false), 'password_request',
    'Password reset request', '@' || new.entered_username || ' requested a password reset.',
    '/admin/requests.html', null);
  return new;
end;
$$;

create trigger password_reset_requests_notification
  after insert on public.password_reset_requests
  for each row execute function public.password_request_notification();

-- ============================================================
-- WHATSAPP AFTER CANCELLATION: only the booking member can get the instructor phone.
-- ============================================================
create function public.get_instructor_phone(p_booking_id uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me public.profiles;
  v_phone text;
begin
  v_me := public.caller_profile();
  select h.phone into v_phone
  from public.bookings k
  join public.classes d on d.id = k.class_id
  join public.profiles h on h.id = d.instructor_id
  where k.id = p_booking_id and k.member_id = v_me.id;
  return v_phone;
end;
$$;

-- ============================================================
-- FUNCTION PERMISSIONS
-- ============================================================
revoke all on function
  public.format_date_long(date),
  public.send_notification(uuid[], text, text, text, text, uuid),
  public.staff_recipients(boolean),
  public.booking_notification(),
  public.exception_notification(),
  public.password_request_notification(),
  public.get_instructor_phone(uuid)
from public, anon, authenticated;

grant execute on function public.get_instructor_phone(uuid) to authenticated;
