-- Profile: photo, short about text, and facility member list.
--   * A member can update about and photo_path only on their own row, never the role.
--   * Photos are in a private storage bucket; only signed-in active users can view them,
--     and each user can upload or delete only in their own folder (<user id>/...).
--   * The facility member list shows active members' names, phones, photos, and about text.

-- 1) PROFILE COLUMNS
alter table public.profiles add column about text check (char_length(about) <= 150);
alter table public.profiles add column photo_path text;
alter table public.profiles add constraint profiles_photo_path_own
  check (photo_path is null or photo_path like id::text || '/%');

grant update (about, photo_path) on public.profiles to authenticated;
create policy profiles_own_update on public.profiles for update to authenticated
  using (id = (select auth.uid()) and active)
  with check (id = (select auth.uid()));

-- 2) FACILITY MEMBERS (name, phone, photo, about, and role)
create function public.facility_members()
returns table (id uuid, full_name text, phone text, about text, photo_path text, role text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform public.caller_profile();
  return query
  select p.id, p.full_name, p.phone, p.about, p.photo_path, p.role
  from public.profiles p
  where p.active
  order by p.full_name;
end;
$$;

revoke all on function public.facility_members() from public, anon, authenticated;
grant execute on function public.facility_members() to authenticated;

-- 3) PHOTO STORAGE (private; at most 300 KB; JPEG, WebP, or PNG)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('profile-photos', 'profile-photos', false, 307200, array['image/jpeg', 'image/webp', 'image/png']);

-- Read: every signed-in active user.
create policy profile_photo_read on storage.objects for select to authenticated
  using (
    bucket_id = 'profile-photos'
    and exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.active)
  );

-- Upload, update, and delete: own folder only.
create policy profile_photo_upload on storage.objects for insert to authenticated
  with check (
    bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );
create policy profile_photo_update on storage.objects for update to authenticated
  using (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy profile_photo_delete on storage.objects for delete to authenticated
  using (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
