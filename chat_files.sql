-- SiteUnion database setup, step 14: photos and PDFs in chats.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Needs chat.sql to have been run first.
--
-- Rules:
--  * Photos (JPEG) and PDFs only, 10 MB at most. The app shrinks photos before sending.
--  * Files sit in a PRIVATE store. Only the worker and the agency team in that chat can open one,
--    and only through their own login (no public links).
--  * You can only send while a shift is booked between you, the same as text.
--  * Nobody can change or replace a file once it is sent. The person who sent it can delete their
--    own files (for example when they delete their account).
--  * Your own uploads stay visible to you.

begin;

alter table public.messages
  add column attachment_path text,
  add column attachment_name text,
  add column attachment_kind text check (attachment_kind in ('image', 'pdf')),
  add column attachment_size int;
alter table public.messages drop constraint messages_body_check;
alter table public.messages add constraint messages_body_check
  check (char_length(body) <= 1000 and (char_length(body) >= 1 or attachment_path is not null));
alter table public.messages add constraint messages_attachment_whole
  check ((attachment_path is null) = (attachment_kind is null) and (attachment_path is null) = (attachment_name is null));
create unique index messages_one_file on public.messages (attachment_path);

-- A private place for chat files: 10MB at most, JPEG or PDF only
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('chat-files', 'chat-files', false, 10485760, array['image/jpeg', 'application/pdf'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

---------------------------------------------------------------- Who may touch a file

-- Files are stored as  <agency id>/<worker id>/<random name>.  This says whether the caller may use
-- that place: a worker with a booking with that agency (to open) or a booked one (to send),
-- or a member of that agency with that worker booked.
create function public.can_use_chat_file(p_path text, p_sending boolean) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  a uuid;
  w uuid;
  parts text[] := string_to_array(p_path, '/');
begin
  if me is null or array_length(parts, 1) <> 3 then return false; end if;
  if parts[1] !~ '^[0-9a-f-]{36}$' or parts[2] !~ '^[0-9a-f-]{36}$' then return false; end if;
  a := parts[1]::uuid; w := parts[2]::uuid;
  if w = me then
    return exists (select 1 from public.profiles where id = me and account_type = 'worker')
       and exists (select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
                   where b.worker_id = w and s.agency_id = a and (not p_sending or b.status = 'booked'));
  end if;
  return public.my_agency() = a
     and exists (select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
                 where b.worker_id = w and s.agency_id = a and b.status = 'booked');
end;
$$;
revoke execute on function public.can_use_chat_file(text, boolean) from public, anon;
grant execute on function public.can_use_chat_file(text, boolean) to authenticated;

create policy "SiteUnion send chat file" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'chat-files' and (select public.can_use_chat_file(name, true)));
create policy "SiteUnion open chat file" on storage.objects
  for select to authenticated
  using (bucket_id = 'chat-files' and ((select public.can_use_chat_file(name, false)) or owner_id = (select auth.uid())::text));
create policy "SiteUnion remove own chat file" on storage.objects
  for delete to authenticated
  using (bucket_id = 'chat-files' and owner_id = (select auth.uid())::text);

---------------------------------------------------------------- Sending a file

-- Called after the file is uploaded. The name, type and size are checked against what is really stored.
create function public.send_chat_file(p_other uuid, p_path text, p_name text, p_kind text, p_body text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  pr record;
  bid uuid;
  newest bigint;
  words text := trim(coalesce(p_body, ''));
  clean text := left(regexp_replace(trim(coalesce(p_name, '')), '[^A-Za-z0-9 ._()-]', '', 'g'), 80);
  stored record;
begin
  select * into pr from public.chat_pair(p_other);
  if p_kind not in ('image', 'pdf') then raise exception 'That kind of file isn''t allowed.'; end if;
  if split_part(p_path, '/', 1) <> pr.agency::text or split_part(p_path, '/', 2) <> pr.worker::text
     or array_length(string_to_array(p_path, '/'), 1) <> 3 then
    raise exception 'That file isn''t for this chat.'; end if;
  if p_path !~ ('\.' || case p_kind when 'image' then 'jpg' else 'pdf' end || '$') then
    raise exception 'That kind of file isn''t allowed.'; end if;
  select o.name, (o.metadata ->> 'size')::int as size into stored from storage.objects o
  where o.bucket_id = 'chat-files' and o.name = p_path and o.owner_id = me::text;
  if not found then raise exception 'The file didn''t upload. Please try again.'; end if;
  if char_length(words) > 1000 then raise exception 'Write a message of up to 1000 characters.'; end if;
  if clean = '' then clean := case p_kind when 'image' then 'Photo.jpg' else 'Document.pdf' end; end if;

  select b.id into bid from public.bookings b join public.shifts s on s.id = b.shift_id
  where b.worker_id = pr.worker and s.agency_id = pr.agency and b.status = 'booked'
  order by (s.end_date >= public.uk_today()) desc, s.start_date desc limit 1;
  if bid is null then
    raise exception 'This shift is no longer booked, so you can''t send messages about it.'; end if;
  if (select count(*) from public.messages where sender_id = me and created_at > now() - interval '1 minute') >= 20 then
    raise exception 'You are sending messages very quickly. Please wait a minute.'; end if;

  insert into public.messages (booking_id, sender_id, body, attachment_path, attachment_name, attachment_kind, attachment_size)
  values (bid, me, words, p_path, clean, p_kind, stored.size);

  select max(m.id) into newest
  from public.messages m join public.bookings bm on bm.id = m.booking_id join public.shifts sm on sm.id = bm.shift_id
  where sm.agency_id = pr.agency and bm.worker_id = pr.worker;
  insert into public.chat_reads (user_id, agency_id, worker_id, last_id)
  values (me, pr.agency, pr.worker, coalesce(newest, 0))
  on conflict (user_id, agency_id, worker_id)
  do update set last_id = greatest(public.chat_reads.last_id, excluded.last_id);
end;
$$;

-- Every chat file this person has uploaded, so they can be removed when the account is deleted
create function public.my_chat_files() returns setof text
language sql stable security definer set search_path = '' as $$
  select name from storage.objects where bucket_id = 'chat-files' and owner_id = auth.uid()::text;
$$;

-- Deleting an account now also checks chat files have been removed
create or replace function public.delete_account() returns void
language plpgsql security definer set search_path = '' as $$
declare why text := public.delete_blocker();
begin
  if auth.uid() is null then raise exception 'Log in first.'; end if;
  if why is not null then raise exception '%', why; end if;
  if exists (select 1 from storage.objects
             where bucket_id = 'documents' and (storage.foldername(name))[1] = auth.uid()::text)
     or exists (select 1 from storage.objects where bucket_id = 'chat-files' and owner_id = auth.uid()::text) then
    raise exception 'Your uploaded files have to be removed first.'; end if;
  delete from auth.users where id = auth.uid();
end;
$$;

---------------------------------------------------------------- The list and the chat now know about files

create or replace function public.my_chats()
returns table (other_id uuid, other_name text, booking_ids uuid[], role text, location text,
               start_date date, end_date date, last_body text, last_at timestamptz, last_mine boolean,
               last_seen boolean, unread int, can_reply boolean, score int, saved text)
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  mine uuid := public.my_agency();
  as_worker boolean := exists (select 1 from public.profiles where id = auth.uid() and account_type = 'worker');
begin
  if not as_worker and mine is null then return; end if;
  return query
  with pairs as (
    select s.agency_id as agency, b.worker_id as worker, array_agg(b.id) as ids, bool_or(b.status = 'booked') as can
    from public.bookings b join public.shifts s on s.id = b.shift_id
    -- A worker sees every agency they have a booking with. An agency sees workers who are booked now.
    where (as_worker and b.worker_id = me) or (not as_worker and s.agency_id = mine and b.status = 'booked')
    group by 1, 2
  ), p as (
    select agency, worker, ids, can, case when as_worker then agency else worker end as other from pairs
  )
  select p.other, o.full_name, p.ids, sh.role, sh.location, sh.start_date, sh.end_date,
    case when lm.attachment_path is not null and lm.body = '' then case lm.attachment_kind when 'image' then 'Photo' else lm.attachment_name end else lm.body end, lm.created_at, lm.sender_id = me,
    -- Seen: the other side has opened the chat since this message
    coalesce(lm.sender_id = me and exists (
      select 1 from public.chat_reads r where r.agency_id = p.agency and r.worker_id = p.worker
        and ((as_worker and r.user_id <> p.worker) or (not as_worker and r.user_id = p.worker))
        and r.last_id >= lm.id), false),
    (select count(*)::int from public.messages m
       join public.bookings bm on bm.id = m.booking_id join public.shifts sm on sm.id = bm.shift_id
       where sm.agency_id = p.agency and bm.worker_id = p.worker
         and m.id > coalesce((select r.last_id from public.chat_reads r
                              where r.user_id = me and r.agency_id = p.agency and r.worker_id = p.worker), 0)
         and ((as_worker and m.sender_id <> me) or (not as_worker and m.sender_id = p.worker))),
    p.can,
    case when not as_worker then (select r.score from public.reliability(p.worker) r) end,
    case when not as_worker then (select sw.category from public.saved_workers sw
                                  where sw.agency_id = p.agency and sw.worker_id = p.worker) end
  from p
  join public.profiles o on o.id = p.other
  -- The shift to show next to their name: a booked one that is current or coming, else the latest
  join lateral (
    select s2.role, s2.location, s2.start_date, s2.end_date
    from public.bookings b2 join public.shifts s2 on s2.id = b2.shift_id
    where b2.worker_id = p.worker and s2.agency_id = p.agency
    order by (b2.status = 'booked') desc, (s2.end_date >= public.uk_today()) desc,
             case when s2.end_date >= public.uk_today() then s2.start_date end asc nulls last, s2.start_date desc
    limit 1) sh on true
  left join lateral (
    select m.id, m.body, m.created_at, m.sender_id, m.attachment_path, m.attachment_kind, m.attachment_name
    from public.messages m join public.bookings bm on bm.id = m.booking_id join public.shifts sm on sm.id = bm.shift_id
    where sm.agency_id = p.agency and bm.worker_id = p.worker
    order by m.id desc limit 1) lm on true
  order by lm.created_at desc nulls last, o.full_name;
end;
$$;

create or replace function public.chat(p_other uuid) returns json
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  pr record;
  newest bigint;
  other_read bigint;
  sh record;
begin
  select * into pr from public.chat_pair(p_other);

  select max(m.id) into newest
  from public.messages m join public.bookings bm on bm.id = m.booking_id join public.shifts sm on sm.id = bm.shift_id
  where sm.agency_id = pr.agency and bm.worker_id = pr.worker;
  insert into public.chat_reads (user_id, agency_id, worker_id, last_id)
  values (me, pr.agency, pr.worker, coalesce(newest, 0))
  on conflict (user_id, agency_id, worker_id)
  do update set last_id = greatest(public.chat_reads.last_id, excluded.last_id);

  -- How far the other side has read
  select max(r.last_id) into other_read from public.chat_reads r
  where r.agency_id = pr.agency and r.worker_id = pr.worker
    and ((pr.as_worker and r.user_id <> pr.worker) or (not pr.as_worker and r.user_id = pr.worker));

  select s2.id, s2.role, s2.location, s2.start_date, s2.end_date, s2.pay_rate into sh
  from public.bookings b2 join public.shifts s2 on s2.id = b2.shift_id
  where b2.worker_id = pr.worker and s2.agency_id = pr.agency
  order by (b2.status = 'booked') desc, (s2.end_date >= public.uk_today()) desc,
           case when s2.end_date >= public.uk_today() then s2.start_date end asc nulls last, s2.start_date desc
  limit 1;

  return json_build_object(
    'other_id', p_other, 'agency_id', pr.agency, 'worker_id', pr.worker,
    'other_name', (select full_name from public.profiles where id = p_other),
    'can_reply', exists (select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
                         where b.worker_id = pr.worker and s.agency_id = pr.agency and b.status = 'booked'),
    'shift', json_build_object('id', sh.id, 'role', sh.role, 'location', sh.location, 'start_date', sh.start_date,
                               'end_date', sh.end_date, 'pay_rate', sh.pay_rate),
    -- The latest 300, oldest first
    'messages', coalesce((
      select json_agg(x order by x.id) from (
        select m.id, m.sender_id = me as mine, p.full_name as name, m.body, m.created_at as at,
               case when m.attachment_path is not null then json_build_object('path', m.attachment_path, 'name', m.attachment_name,
                 'kind', m.attachment_kind, 'size', m.attachment_size) end as file,
               (m.sender_id = me and coalesce(other_read, 0) >= m.id) as seen
        from public.messages m
        join public.bookings bm on bm.id = m.booking_id join public.shifts sm on sm.id = bm.shift_id
        join public.profiles p on p.id = m.sender_id
        where sm.agency_id = pr.agency and bm.worker_id = pr.worker
        order by m.id desc limit 300) x), '[]'::json));
end;
$$;

---------------------------------------------------------------- Who can call what

revoke execute on function public.send_chat_file(uuid, text, text, text, text), public.my_chat_files()
  from public, anon, authenticated;
grant execute on function public.send_chat_file(uuid, text, text, text, text), public.my_chat_files() to authenticated;

commit;
