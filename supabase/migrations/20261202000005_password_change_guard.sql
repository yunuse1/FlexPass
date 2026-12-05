-- TC-45 fix: a user who still has to change a temporary password must not reach any RPC.
-- Before: my_membership() and every RPC that tests the role only through is_admin() / is_instructor_or_admin()
-- (plan_save, membership_*, payment_record, dashboard_stats, RLS policies for staff) ignored profiles.must_change_password.
-- caller_profile() already refused these users; this brings the remaining entry points in line.
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.profiles
    where id = (select auth.uid()) and role = 'admin' and active and not must_change_password
  );
$$;

create or replace function public.is_instructor_or_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.profiles
    where id = (select auth.uid()) and role in ('instructor', 'admin') and active and not must_change_password
  );
$$;

create or replace function public.my_membership()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_me public.profiles; v_member uuid; v_result jsonb;
begin
  v_me := public.caller_profile();
  if v_me.role <> 'member' then raise exception 'Members only'; end if;
  v_member := v_me.id;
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
