-- SiteUnion database setup, step 7: card and certificate uploads.
-- Run once in Supabase: SQL Editor > New query > paste > change the email below > Run.

begin;

-- The person allowed to check cards. Nobody can switch this on from the app.
alter table public.profiles add column is_admin boolean not null default false;

do $$
declare my_email text := 'PUT-YOUR-EMAIL-HERE';  -- <<< change this to the email you log in with
begin
  update public.profiles set is_admin = true
  where id = (select id from auth.users where lower(email) = lower(trim(my_email)));
  if not found then
    raise exception 'No account uses that email. Change PUT-YOUR-EMAIL-HERE to the email you log in with, then press Run again.';
  end if;
end $$;

create function public.is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select is_admin from public.profiles where id = auth.uid()), false);
$$;
revoke execute on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

-- A private place for the photos: 5MB at most, images or PDF only
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('documents', 'documents', false, 5242880, array['image/jpeg', 'application/pdf'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

create table public.documents (
  id uuid primary key default gen_random_uuid(),
  worker_id uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  kind text not null check (char_length(kind) between 1 and 60),
  file_path text not null unique,
  expires_on date,
  status text not null default 'pending' check (status in ('pending', 'verified', 'rejected')),
  note text,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid
);
alter table public.documents enable row level security;
revoke all on public.documents from anon, authenticated;
grant select, delete on public.documents to authenticated;
-- Workers can't write "status", so nobody can verify themselves this way
grant insert (kind, file_path, expires_on) on public.documents to authenticated;

create policy "Read own documents, checker reads all" on public.documents
  for select to authenticated using (worker_id = (select auth.uid()) or (select public.is_admin()));
create policy "Workers add own documents" on public.documents
  for insert to authenticated with check (
    worker_id = (select auth.uid())
    and exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.account_type = 'worker')
    and split_part(file_path, '/', 1) = (select auth.uid())::text
    and exists (select 1 from storage.objects o where o.bucket_id = 'documents' and o.name = file_path)
  );
create policy "Workers delete own documents" on public.documents
  for delete to authenticated using (worker_id = (select auth.uid()));

-- Rules for the files themselves. Each worker has their own folder.
create policy "SiteUnion upload own document" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.account_type = 'worker')
  );
create policy "SiteUnion open own document" on storage.objects
  for select to authenticated using (
    bucket_id = 'documents'
    and ((storage.foldername(name))[1] = (select auth.uid())::text or (select public.is_admin()))
  );
-- A file can only be removed after its record is gone, so a checked photo can't be swapped
create policy "SiteUnion remove own document" on storage.objects
  for delete to authenticated using (
    bucket_id = 'documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and not exists (select 1 from public.documents d where d.file_path = storage.objects.name)
  );

create function public.review_document(p_id uuid, p_ok boolean, p_note text default null,
  p_expires date default null) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Only SiteUnion can check documents.'; end if;
  if not p_ok and char_length(trim(coalesce(p_note, ''))) = 0 then
    raise exception 'Please give a reason.'; end if;
  if p_ok and p_expires < (now() at time zone 'Europe/London')::date then
    raise exception 'That date has passed, so it can''t be verified.'; end if;
  update public.documents set
    status = case when p_ok then 'verified' else 'rejected' end,
    note = case when p_ok then null else left(trim(p_note), 300) end,
    expires_on = case when p_ok then p_expires else expires_on end,
    reviewed_at = now(), reviewed_by = auth.uid()
  where id = p_id;
  if not found then raise exception 'Document not found.'; end if;
end;
$$;

-- The checker's list: waiting ones first
create function public.admin_documents()
returns table (id uuid, full_name text, kind text, file_path text, expires_on date, status text)
language sql stable security definer set search_path = '' as $$
  select d.id, p.full_name, d.kind, d.file_path, d.expires_on, d.status
  from public.documents d join public.profiles p on p.id = d.worker_id
  where public.is_admin() and d.status <> 'rejected'
  order by d.status <> 'pending', d.created_at;
$$;

-- Agencies see WHICH cards are verified for people booked with them, never the photos
create function public.booking_cards()
returns table (booking_id uuid, kind text, expires_on date)
language sql stable security definer set search_path = '' as $$
  select b.id, d.kind, d.expires_on
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = auth.uid()
  join public.documents d on d.worker_id = b.worker_id and d.status = 'verified'
    and (d.expires_on is null or d.expires_on >= (now() at time zone 'Europe/London')::date)
  where b.status = 'booked'
  order by d.kind;
$$;

revoke execute on function public.review_document(uuid, boolean, text, date),
  public.admin_documents(), public.booking_cards() from public, anon;
grant execute on function public.review_document(uuid, boolean, text, date),
  public.admin_documents(), public.booking_cards() to authenticated;

commit;
