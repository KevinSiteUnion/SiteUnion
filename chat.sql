-- SiteUnion database setup, step 13: chats like WhatsApp.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Needs messages.sql and proposals.sql to have been run first.
--
-- Until now a conversation belonged to one shift. Now there is one chat between a worker and an
-- agency, and every shift they share goes into it. Contacts are the workers an agency has booked and
-- the agencies a worker has booked with, so you can start a chat before anyone has written.
-- Nothing is lost: old messages show up in the new chat.

begin;

-- How far each person has read each chat. The other side sees this as the double tick.
create table public.chat_reads (
  user_id uuid not null references public.profiles (id) on delete cascade,
  agency_id uuid not null references public.profiles (id) on delete cascade,
  worker_id uuid not null references public.profiles (id) on delete cascade,
  last_id bigint not null default 0,
  primary key (user_id, agency_id, worker_id)
);
alter table public.chat_reads enable row level security;
revoke all on public.chat_reads from anon, authenticated;

-- Who is in this chat, and may the caller open it? Not callable from the app.
-- A worker may open a chat with any agency they have a booking with (even a cancelled one, to read it).
-- An agency may open a chat with any worker currently booked on one of its shifts.
create function public.chat_pair(p_other uuid, out agency uuid, out worker uuid, out as_worker boolean)
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  mine uuid := public.my_agency();
begin
  if me is null then raise exception 'Log in first.'; end if;
  if exists (select 1 from public.profiles where id = me and account_type = 'worker') then
    as_worker := true; worker := me; agency := p_other;
    if not exists (select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
                   where b.worker_id = me and s.agency_id = p_other) then
      raise exception 'Conversation not found.'; end if;
  elsif mine is not null then
    as_worker := false; agency := mine; worker := p_other;
    if not exists (select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
                   where b.worker_id = p_other and s.agency_id = mine and b.status = 'booked') then
      raise exception 'Conversation not found.'; end if;
  else
    raise exception 'Conversation not found.';
  end if;
end;
$$;

---------------------------------------------------------------- The list: chats first, then contacts

create function public.my_chats()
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
    lm.body, lm.created_at, lm.sender_id = me,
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
    select m.id, m.body, m.created_at, m.sender_id
    from public.messages m join public.bookings bm on bm.id = m.booking_id join public.shifts sm on sm.id = bm.shift_id
    where sm.agency_id = p.agency and bm.worker_id = p.worker
    order by m.id desc limit 1) lm on true
  order by lm.created_at desc nulls last, o.full_name;
end;
$$;

---------------------------------------------------------------- One chat

-- Opens the chat and marks it read for the person who opened it
create function public.chat(p_other uuid) returns json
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
    'other_id', p_other,
    'other_name', (select full_name from public.profiles where id = p_other),
    'can_reply', exists (select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
                         where b.worker_id = pr.worker and s.agency_id = pr.agency and b.status = 'booked'),
    'shift', json_build_object('id', sh.id, 'role', sh.role, 'location', sh.location, 'start_date', sh.start_date,
                               'end_date', sh.end_date, 'pay_rate', sh.pay_rate),
    -- The latest 300, oldest first
    'messages', coalesce((
      select json_agg(x order by x.id) from (
        select m.id, m.sender_id = me as mine, p.full_name as name, m.body, m.created_at as at,
               (m.sender_id = me and coalesce(other_read, 0) >= m.id) as seen
        from public.messages m
        join public.bookings bm on bm.id = m.booking_id join public.shifts sm on sm.id = bm.shift_id
        join public.profiles p on p.id = m.sender_id
        where sm.agency_id = pr.agency and bm.worker_id = pr.worker
        order by m.id desc limit 300) x), '[]'::json));
end;
$$;

-- Sends into the chat. It is filed under the current booking between the two, so all the
-- usual rules apply (booked only, 1000 characters, 20 a minute, phone alert without the text).
create function public.send_chat(p_other uuid, p_body text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  pr record;
  bid uuid;
  newest bigint;
begin
  select * into pr from public.chat_pair(p_other);
  select b.id into bid from public.bookings b join public.shifts s on s.id = b.shift_id
  where b.worker_id = pr.worker and s.agency_id = pr.agency and b.status = 'booked'
  order by (s.end_date >= public.uk_today()) desc, s.start_date desc limit 1;
  if bid is null then
    raise exception 'This shift is no longer booked, so you can''t send messages about it.'; end if;

  perform public.send_message(bid, p_body);

  select max(m.id) into newest
  from public.messages m join public.bookings bm on bm.id = m.booking_id join public.shifts sm on sm.id = bm.shift_id
  where sm.agency_id = pr.agency and bm.worker_id = pr.worker;
  insert into public.chat_reads (user_id, agency_id, worker_id, last_id)
  values (me, pr.agency, pr.worker, coalesce(newest, 0))
  on conflict (user_id, agency_id, worker_id)
  do update set last_id = greatest(public.chat_reads.last_id, excluded.last_id);
end;
$$;

---------------------------------------------------------------- Who can call what

revoke execute on function public.chat_pair(uuid), public.my_chats(), public.chat(uuid),
  public.send_chat(uuid, text) from public, anon, authenticated;
grant execute on function public.my_chats(), public.chat(uuid), public.send_chat(uuid, text) to authenticated;

commit;
