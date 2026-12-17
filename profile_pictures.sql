-- SiteUnion database setup: profile pictures for workers.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Needs more_features.sql (for my_agency) and booking.sql to have been run first.
--
-- A worker can add ONE optional profile picture. It is stored privately.
--   * Only the worker, and an agency the worker is currently booked with, can open it.
--   * The worker can change or delete it at any time.
--   * SiteUnion does not check the picture. It is a small square JPEG made by the app.

begin;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', false, 307200, array['image/jpeg'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

-- Is the signed-in agency allowed to see this worker's picture? Only while the worker is booked with it.
create function public.can_see_avatar(p_path text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  a uuid := public.my_agency();
  parts text[] := string_to_array(p_path, '/');
  w uuid;
begin
  if a is null or array_length(parts, 1) <> 2 or parts[2] <> 'avatar.jpg' or parts[1] !~ '^[0-9a-f-]{36}$' then
    return false;
  end if;
  w := parts[1]::uuid;
  return exists (select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
                 where b.worker_id = w and s.agency_id = a and b.status = 'booked');
end;
$$;

-- The app asks this for a booking on the agency's own shift: where is the worker's picture, if there is one?
create function public.booking_avatar(p_booking uuid) returns text
language sql stable security definer set search_path = '' as $$
  select o.name
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = public.my_agency()
  join storage.objects o on o.bucket_id = 'avatars' and o.name = b.worker_id::text || '/avatar.jpg'
  where b.id = p_booking and b.status = 'booked';
$$;

create policy "SiteUnion add own profile picture" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'avatars'
    and name = (select auth.uid())::text || '/avatar.jpg'
    and exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.account_type = 'worker')
  );
create policy "SiteUnion change own profile picture" on storage.objects
  for update to authenticated
  using (bucket_id = 'avatars' and name = (select auth.uid())::text || '/avatar.jpg')
  with check (bucket_id = 'avatars' and name = (select auth.uid())::text || '/avatar.jpg');
create policy "SiteUnion open profile picture" on storage.objects
  for select to authenticated using (
    bucket_id = 'avatars'
    and (name = (select auth.uid())::text || '/avatar.jpg' or (select public.can_see_avatar(name)))
  );
create policy "SiteUnion remove own profile picture" on storage.objects
  for delete to authenticated using (
    bucket_id = 'avatars' and name = (select auth.uid())::text || '/avatar.jpg'
  );

revoke execute on function public.can_see_avatar(text), public.booking_avatar(uuid) from public, anon;
grant execute on function public.can_see_avatar(text), public.booking_avatar(uuid) to authenticated;

commit;
