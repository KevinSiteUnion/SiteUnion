-- SiteUnion database setup: right to work photo on the worker's profile.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Needs right_to_work.sql, more_features.sql and chat_files.sql to have been run first.
--
-- A worker adds ONE photo (passport, share code or other document). It is stored privately.
--   * Only the worker, and an approved agency the worker is currently booked with, can open it.
--   * An agency has to ask the database for it first. That is written down (who, when), and the
--     worker can see the list. Without that record, the file will not open.
--   * The worker can delete it at any time.
--   * Adding a photo is optional. A worker can still say "I have the right to work" without one.
-- SiteUnion does NOT carry out the legal check. The agency still has to do it (see the privacy page).

begin;

---------------------------------------------------------------- The private place for the photo

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('rtw-photos', 'rtw-photos', false, 5242880, array['image/jpeg'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

alter table public.rtw_declarations
  add column photo_path text unique,
  add column photo_at timestamptz,
  add column problem text,
  add column problem_by text,
  add column problem_at timestamptz;

-- Every time an agency opens the photo. The worker can read their own list.
create table public.rtw_views (
  id bigint generated always as identity primary key,
  worker_id uuid not null references public.profiles (id) on delete cascade,
  agency_id uuid not null references public.profiles (id) on delete cascade,
  viewer_id uuid not null references public.profiles (id) on delete cascade,
  viewed_at timestamptz not null default now()
);
create index rtw_views_lookup on public.rtw_views (worker_id, viewer_id, viewed_at desc);
alter table public.rtw_views enable row level security;
revoke all on public.rtw_views from anon, authenticated;

---------------------------------------------------------------- Who may open the file

-- Is this the worker's current photo, and is the signed-in agency allowed to see it right now?
-- Allowed only if: approved agency, the worker is booked on one of its shifts that hasn't finished,
-- and the app has just recorded the view (within 5 minutes).
create function public.can_see_rtw_photo(p_path text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  a uuid := public.my_agency();
  parts text[] := string_to_array(p_path, '/');
  w uuid;
begin
  if a is null or array_length(parts, 1) <> 2 or parts[1] !~ '^[0-9a-f-]{36}$' then return false; end if;
  w := parts[1]::uuid;
  return exists (select 1 from public.rtw_declarations d where d.worker_id = w and d.photo_path = p_path)
    and exists (select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
                where b.worker_id = w and s.agency_id = a and b.status = 'booked'
                  and s.end_date >= public.uk_today())
    and exists (select 1 from public.rtw_views v
                where v.worker_id = w and v.agency_id = a and v.viewer_id = auth.uid()
                  and v.viewed_at > now() - interval '5 minutes');
end;
$$;

create policy "SiteUnion add own right to work photo" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'rtw-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and array_length(string_to_array(name, '/'), 1) = 2
    and name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$'
    and exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.account_type = 'worker')
  );
create policy "SiteUnion open right to work photo" on storage.objects
  for select to authenticated using (
    bucket_id = 'rtw-photos'
    and ((storage.foldername(name))[1] = (select auth.uid())::text or (select public.can_see_rtw_photo(name)))
  );
-- A file can only be removed once the profile no longer points to it
create policy "SiteUnion remove own right to work photo" on storage.objects
  for delete to authenticated using (
    bucket_id = 'rtw-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and not exists (select 1 from public.rtw_declarations d where d.photo_path = storage.objects.name)
  );

---------------------------------------------------------------- The worker's side

-- Saves what the worker is showing, and (optionally) the photo already uploaded to their folder.
-- Returns the path of the photo this replaces, so the app can delete that file.
create function public.save_rtw(p_proof text, p_path text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  old text;
begin
  if not exists (select 1 from public.profiles where id = me and account_type = 'worker') then
    raise exception 'Only workers can do this.'; end if;
  if p_proof not in ('British or Irish passport', 'Home Office share code', 'Other documents') then
    raise exception 'Pick what you can show.'; end if;
  if p_path is not null then
    if split_part(p_path, '/', 1) <> me::text or p_path !~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$' then
      raise exception 'That photo is not yours.'; end if;
    if not exists (select 1 from storage.objects o where o.bucket_id = 'rtw-photos' and o.name = p_path) then
      raise exception 'The photo did not upload. Please try again.'; end if;
  end if;
  select photo_path into old from public.rtw_declarations where worker_id = me;
  insert into public.rtw_declarations (worker_id, proof, photo_path, photo_at)
  values (me, p_proof, p_path, case when p_path is null then null else now() end)
  on conflict (worker_id) do update set
    proof = excluded.proof, declared_at = now(),
    photo_path = coalesce(excluded.photo_path, public.rtw_declarations.photo_path),
    photo_at = case when excluded.photo_path is null then public.rtw_declarations.photo_at else now() end,
    problem = case when excluded.photo_path is null then public.rtw_declarations.problem else null end,
    problem_by = case when excluded.photo_path is null then public.rtw_declarations.problem_by else null end,
    problem_at = case when excluded.photo_path is null then public.rtw_declarations.problem_at else null end;
  return case when old is distinct from p_path and p_path is not null then old end;
end;
$$;

-- Takes the photo off the profile. Returns its path, so the app can delete the file.
-- The worker still counts as having said they have the right to work.
create function public.remove_rtw_photo() returns text
language plpgsql security definer set search_path = '' as $$
declare old text;
begin
  select photo_path into old from public.rtw_declarations where worker_id = auth.uid();
  update public.rtw_declarations set photo_path = null, photo_at = null, problem = null, problem_by = null, problem_at = null
  where worker_id = auth.uid();
  return old;
end;
$$;

-- Which agencies have opened the photo, newest first
create function public.my_rtw_views() returns table (agency text, viewed_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select a.full_name, v.viewed_at
  from public.rtw_views v join public.profiles a on a.id = v.agency_id
  where v.worker_id = auth.uid()
  order by v.viewed_at desc limit 20;
$$;

---------------------------------------------------------------- The agency's side

-- What an agency sees about people booked on its shifts (now says whether there is a photo)
drop function public.booking_right_to_work();
create function public.booking_right_to_work()
returns table (booking_id uuid, proof text, method text, checked_on date, recheck_on date,
               has_photo boolean, photo_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select b.id, d.proof, c.method, c.checked_on, c.recheck_on, d.photo_path is not null, d.photo_at
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = public.my_agency()
  left join public.rtw_declarations d on d.worker_id = b.worker_id
  left join public.rtw_checks c on c.worker_id = b.worker_id and c.agency_id = public.my_agency()
  where b.status = 'booked';
$$;

-- Opens the photo. This records the view first; the file then opens for 5 minutes.
create function public.open_rtw_photo(p_booking uuid) returns json
language plpgsql security definer set search_path = '' as $$
declare
  a uuid := public.my_agency();
  w uuid;
  d public.rtw_declarations;
begin
  select b.worker_id into w from public.bookings b join public.shifts s on s.id = b.shift_id
  where b.id = p_booking and s.agency_id = a and b.status = 'booked' and s.end_date >= public.uk_today();
  if not found then raise exception 'Booking not found.'; end if;
  select * into d from public.rtw_declarations where worker_id = w;
  if not found or d.photo_path is null then raise exception 'There is no photo.'; end if;
  insert into public.rtw_views (worker_id, agency_id, viewer_id) values (w, a, auth.uid());
  perform public.log_activity('opened a right to work photo', w);
  return json_build_object('path', d.photo_path, 'proof', d.proof);
end;
$$;

-- "Something is wrong": the worker is told, and asked to add a new photo
create function public.flag_rtw_photo(p_booking uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  a uuid := public.my_agency();
  w uuid;
  why text := left(trim(coalesce(p_reason, '')), 200);
  who text;
begin
  if why = '' then raise exception 'Please say what is wrong.'; end if;
  select b.worker_id into w from public.bookings b join public.shifts s on s.id = b.shift_id
  where b.id = p_booking and s.agency_id = a and b.status = 'booked';
  if not found then raise exception 'Booking not found.'; end if;
  select full_name into who from public.profiles where id = a;
  update public.rtw_declarations set problem = why, problem_by = who, problem_at = now() where worker_id = w;
  if not found then raise exception 'They have not added anything yet.'; end if;
  -- The old check no longer stands for this agency
  delete from public.rtw_checks where agency_id = a and worker_id = w;
  perform public.log_activity('said there is a problem with a right to work photo', w);
  perform public.queue_alert(w, 'Right to work', who || ' says there is a problem. Please open your Profile.');
end;
$$;

---------------------------------------------------------------- Deleting an account

create or replace function public.delete_account() returns void
language plpgsql security definer set search_path = '' as $$
declare why text := public.delete_blocker();
begin
  if auth.uid() is null then raise exception 'Log in first.'; end if;
  if why is not null then raise exception '%', why; end if;
  if exists (select 1 from storage.objects
             where bucket_id in ('documents', 'rtw-photos') and (storage.foldername(name))[1] = auth.uid()::text)
     or exists (select 1 from storage.objects where bucket_id = 'chat-files' and owner_id = auth.uid()::text) then
    raise exception 'Your uploaded files have to be removed first.'; end if;
  delete from auth.users where id = auth.uid();
end;
$$;

revoke execute on function public.can_see_rtw_photo(text), public.save_rtw(text, text), public.remove_rtw_photo(),
  public.my_rtw_views(), public.booking_right_to_work(), public.open_rtw_photo(uuid),
  public.flag_rtw_photo(uuid, text) from public, anon;
grant execute on function public.can_see_rtw_photo(text), public.save_rtw(text, text), public.remove_rtw_photo(),
  public.my_rtw_views(), public.booking_right_to_work(), public.open_rtw_photo(uuid),
  public.flag_rtw_photo(uuid, text) to authenticated;

commit;
