-- Calendar roster: names only for approved participants in a session date range.
-- Any signed-in active user can call this to see who is attending a class.
-- Phone numbers, emergency contacts, and administrator notes are not returned.
-- Members who report that they cannot attend this week are omitted from the list.

create function public.session_roster(p_start_date date, p_end_date date)
returns table (class_id uuid, session_date date, member_id uuid, full_name text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform public.caller_profile();
  if p_end_date < p_start_date or p_end_date - p_start_date > 62 then
    raise exception 'Invalid session date range.';
  end if;

  return query
  select d.id, g.t::date, p.id, p.full_name
  from generate_series(p_start_date::timestamp, p_end_date::timestamp, interval '1 day') g(t)
  join public.classes d
    on d.active and d.weekday = extract(isodow from g.t)::int and (d.class_date is null or d.class_date = g.t::date)
  join public.bookings k
    on k.class_id = d.id and k.status = 'approved'
   and ((k.booking_type = 'single' and k.session_date = g.t::date) or (k.booking_type = 'weekly' and k.start_date <= g.t::date))
  join public.profiles p on p.id = k.member_id and p.active
  where not exists (
    select 1 from public.booking_exceptions i where i.booking_id = k.id and i.session_date = g.t::date)
  order by g.t, d.start_time, p.full_name;
end;
$$;

revoke all on function public.session_roster(date, date) from public, anon, authenticated;
grant execute on function public.session_roster(date, date) to authenticated;
