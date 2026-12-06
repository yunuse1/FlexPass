-- Class rule update.
--   * Class name is from the fixed list: Training, Trial, Technique, Basics.
--     (Applies only to new or renamed classes; existing names are preserved.)
--   * Capacity is required and must be 1-4.
--   * Only an instructor can teach a class; administrators can no longer teach.

-- 1) FIXED CLASS NAMES
create function public.check_class_name()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.name not in ('Training', 'Trial', 'Technique', 'Basics') then
    raise exception 'Class name must be one of: Training, Trial, Technique, Basics.';
  end if;
  return new;
end;
$$;

create trigger classes_name_check
  before insert or update of name on public.classes
  for each row execute function public.check_class_name();

-- 2) CAPACITY 1-4 AND REQUIRED (existing classes are in range)
alter table public.classes drop constraint classes_capacity_check;
alter table public.classes add constraint classes_capacity_check check (capacity between 1 and 4);
alter table public.classes alter column capacity set not null;

-- 3) INSTRUCTOR MUST BE ACTIVE
create or replace function public.check_class_instructor()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.profiles where id = new.instructor_id and role = 'instructor' and active
  ) then
    raise exception 'The selected person is not an active instructor.';
  end if;
  return new;
end;
$$;

revoke all on function public.check_class_name() from public, anon, authenticated;
