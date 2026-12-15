-- SiteUnion database setup, step 15: voice and video calls.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Needs chat.sql and chat_files.sql to have been run first.
--
-- Rules:
--  * You can only call someone you could message: a worker and an agency with a booked shift together.
--  * Anyone in the agency team can answer a call from a worker. The first to answer takes it.
--  * A call rings for 60 seconds, then counts as missed. One call at a time per person.
--  * The calls themselves go phone to phone. This database only passes the set-up messages between the
--    two phones, and deletes them with the call after a week. Nothing is recorded.
--  * Each call leaves one line in the chat (missed, or how long it lasted). Never the sound or video.

begin;

alter table public.messages
  add column call_kind text check (call_kind in ('audio', 'video')),
  add column call_result text check (call_result in ('missed', 'declined', 'cancelled', 'ended')),
  add column call_secs int;

create table public.calls (
  id uuid primary key default gen_random_uuid(),
  agency_id uuid not null references public.profiles (id) on delete cascade,
  worker_id uuid not null references public.profiles (id) on delete cascade,
  caller_id uuid not null references public.profiles (id) on delete cascade,
  answered_by uuid references public.profiles (id) on delete set null,
  kind text not null check (kind in ('audio', 'video')),
  status text not null default 'ringing' check (status in ('ringing', 'active', 'ended', 'declined', 'missed', 'cancelled')),
  created_at timestamptz not null default now(),
  answered_at timestamptz,
  ended_at timestamptz
);
create index calls_live on public.calls (status) where status in ('ringing', 'active');

-- The set-up messages the two phones pass to each other (an offer, an answer, network routes)
create table public.call_signals (
  id bigint generated always as identity primary key,
  call_id uuid not null references public.calls (id) on delete cascade,
  from_user uuid not null references public.profiles (id) on delete cascade,
  kind text not null check (kind in ('offer', 'answer', 'ice')),
  payload jsonb not null,
  created_at timestamptz not null default now()
);
create index call_signals_by_call on public.call_signals (call_id, id);

alter table public.calls enable row level security;
alter table public.call_signals enable row level security;
revoke all on public.calls, public.call_signals from anon, authenticated;

---------------------------------------------------------------- Finishing a call

-- Ends a call that is still live and leaves one line in the chat. Not callable from the app.
create function public.finish_call(p_call uuid, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  c public.calls;
  bid uuid;
  secs int;
  nice text := case when (select kind from public.calls where id = p_call) = 'video' then 'video' else 'voice' end;
begin
  update public.calls set status = p_status, ended_at = now()
  where id = p_call and status in ('ringing', 'active') returning * into c;
  if not found then return; end if;
  secs := case when c.answered_at is not null then greatest(1, extract(epoch from (now() - c.answered_at))::int) end;
  -- Filed under their current booking, or any booking they have if none is current
  select b.id into bid from public.bookings b join public.shifts s on s.id = b.shift_id
  where b.worker_id = c.worker_id and s.agency_id = c.agency_id
  order by (b.status = 'booked') desc, (s.end_date >= public.uk_today()) desc, s.start_date desc limit 1;
  if bid is null then return; end if;
  insert into public.messages (booking_id, sender_id, body, call_kind, call_result, call_secs)
  values (bid, c.caller_id,
    case when p_status = 'ended' then initcap(nice) || ' call · ' || (secs / 60) || ':' || lpad((secs % 60)::text, 2, '0')
         else 'Missed ' || nice || ' call' end,
    c.kind, p_status, secs);
end;
$$;

-- Ringing too long counts as missed. Very old calls and their set-up messages are cleared away.
create function public.call_tidy() returns void
language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  for r in select id from public.calls where status = 'ringing' and created_at < now() - interval '60 seconds' loop
    perform public.finish_call(r.id, 'missed');
  end loop;
  for r in select id from public.calls where status = 'active' and answered_at < now() - interval '4 hours' loop
    perform public.finish_call(r.id, 'ended');
  end loop;
  delete from public.calls where created_at < now() - interval '7 days';
end;
$$;

-- Is this person allowed to answer this call?
create function public.is_callee(c public.calls) returns boolean
language sql stable security definer set search_path = '' as $$
  -- A call from the worker rings the agency team. A call from the agency rings the worker only.
  select coalesce(case when c.caller_id = c.worker_id then public.my_agency() = c.agency_id
                       else auth.uid() = c.worker_id end, false);
$$;

---------------------------------------------------------------- Making and answering calls

create function public.start_call(p_other uuid, p_kind text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  pr record;
  new_call uuid;
  who text;
begin
  select * into pr from public.chat_pair(p_other);
  if p_kind not in ('audio', 'video') then raise exception 'Choose a voice or video call.'; end if;
  if not exists (select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
                 where b.worker_id = pr.worker and s.agency_id = pr.agency and b.status = 'booked') then
    raise exception 'This shift is no longer booked, so you can''t call.'; end if;
  perform public.call_tidy();
  if exists (select 1 from public.calls where status in ('ringing', 'active')
             and (caller_id = me or answered_by = me)) then
    raise exception 'You''re already on a call.'; end if;
  if exists (select 1 from public.calls where status in ('ringing', 'active') and worker_id = pr.worker) then
    raise exception 'They''re on another call. Try again in a minute.'; end if;
  if (select count(*) from public.calls where caller_id = me and created_at > now() - interval '10 minutes') >= 8 then
    raise exception 'You''ve made a lot of calls. Please wait a few minutes.'; end if;

  insert into public.calls (agency_id, worker_id, caller_id, kind) values (pr.agency, pr.worker, me, p_kind)
  returning calls.id into new_call;

  -- A phone alert, so the other side can open the app. A problem here must never stop the call.
  begin
    select full_name into who from public.profiles where id = me;
    if pr.as_worker then
      perform public.queue_team_alert(pr.agency, 'Incoming call', who || ' is calling (' || case p_kind when 'video' then 'video' else 'voice' end || ')');
    else
      perform public.queue_alert(pr.worker, 'Incoming call', who || ' is calling (' || case p_kind when 'video' then 'video' else 'voice' end || ')');
    end if;
  exception when others then null;
  end;
  return new_call;
end;
$$;

create function public.answer_call(p_call uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  c public.calls;
begin
  if me is null then raise exception 'Log in first.'; end if;
  perform public.call_tidy();
  select * into c from public.calls where id = p_call for update;
  if not found or not public.is_callee(c) then raise exception 'This call has ended.'; end if;
  if c.status = 'active' and c.answered_by <> me then raise exception 'Someone else answered this call.'; end if;
  if c.status <> 'ringing' then raise exception 'This call has ended.'; end if;
  if exists (select 1 from public.calls where status in ('ringing', 'active') and id <> c.id
             and (caller_id = me or answered_by = me)) then raise exception 'You''re already on a call.'; end if;
  update public.calls set status = 'active', answered_by = me, answered_at = now() where id = p_call;
end;
$$;

create function public.decline_call(p_call uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare c public.calls;
begin
  select * into c from public.calls where id = p_call;
  if not found or not public.is_callee(c) then return; end if;
  if c.status = 'ringing' then perform public.finish_call(p_call, 'declined'); end if;
end;
$$;

-- Hang up. Ringing and you made the call: it is cancelled. Otherwise it ends.
create function public.end_call(p_call uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  c public.calls;
begin
  select * into c from public.calls where id = p_call;
  if not found then return; end if;
  if c.caller_id <> me and coalesce(c.answered_by, '00000000-0000-0000-0000-000000000000') <> me then return; end if;
  perform public.finish_call(p_call, case when c.status = 'ringing' then 'cancelled' else 'ended' end);
end;
$$;

-- The two phones pass set-up messages through here
create function public.send_signal(p_call uuid, p_kind text, p_payload jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  c public.calls;
begin
  select * into c from public.calls where id = p_call;
  if not found or c.status not in ('ringing', 'active') then raise exception 'This call has ended.'; end if;
  if c.caller_id <> me and coalesce(c.answered_by, '00000000-0000-0000-0000-000000000000') <> me then
    raise exception 'This call has ended.'; end if;
  if p_kind not in ('offer', 'answer', 'ice') or p_payload is null or pg_column_size(p_payload) > 20000 then
    raise exception 'That isn''t a valid call message.'; end if;
  if (select count(*) from public.call_signals where call_id = p_call) >= 300 then
    raise exception 'Too many call messages.'; end if;
  insert into public.call_signals (call_id, from_user, kind, payload) values (p_call, me, p_kind, p_payload);
end;
$$;

-- Asked every few seconds by the app. Says who is calling me, how my call is going, and any new
-- set-up messages for it (after the last one I have seen).
create function public.call_poll(p_call uuid default null, p_after bigint default 0) returns json
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  c public.calls;
  mine boolean := false;
  visible boolean := false;
begin
  if me is null then raise exception 'Log in first.'; end if;
  perform public.call_tidy();
  if p_call is not null then
    select * into c from public.calls where id = p_call;
    if found then
      mine := c.caller_id = me or c.answered_by = me;
      visible := mine or (c.status = 'ringing' and public.is_callee(c));
    end if;
  end if;
  return json_build_object(
    'incoming', coalesce((
      select json_agg(json_build_object('id', x.id, 'kind', x.kind, 'from_name', p.full_name, 'at', x.created_at) order by x.created_at)
      from public.calls x join public.profiles p on p.id = x.caller_id
      where x.status = 'ringing' and public.is_callee(x)), '[]'::json),
    'call', case when visible
                 then json_build_object('id', c.id, 'status', c.status, 'kind', c.kind, 'i_called', c.caller_id = me,
                        'answered_by_me', c.answered_by = me,
                        'other_name', (select full_name from public.profiles
                                       where id = case when c.caller_id = me then coalesce(c.answered_by, case when c.worker_id = me then c.agency_id else c.worker_id end)
                                                       else c.caller_id end))
            end,
    'signals', case when mine then coalesce((
        select json_agg(json_build_object('id', s.id, 'kind', s.kind, 'payload', s.payload) order by s.id)
        from public.call_signals s where s.call_id = p_call and s.id > p_after and s.from_user <> me), '[]'::json)
      else '[]'::json end);
end;
$$;

---------------------------------------------------------------- The chat shows call lines; alerts skip finished calls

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
               case when m.call_kind is not null then json_build_object('kind', m.call_kind, 'result', m.call_result, 'secs', m.call_secs) end as call,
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

create or replace function public.alert_message() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  b public.bookings;
  s public.shifts;
  who text;
  what text;
begin
  -- A finished call is just a line in the chat. Only a missed call needs an alert.
  if new.call_result is not null and new.call_result <> 'missed' then return null; end if;
  select * into b from public.bookings where id = new.booking_id;
  select * into s from public.shifts where id = b.shift_id;
  select full_name into who from public.profiles where id = new.sender_id;
  what := who || ' · ' || s.role || ' in ' || s.location || ', ' || to_char(s.start_date, 'FMDy FMDD Mon');
  if new.sender_id = b.worker_id then
    perform public.queue_message_alert(p.id, what) from public.profiles p
    where coalesce(p.agency_id, p.id) = s.agency_id and p.account_type = 'agency';
  else
    perform public.queue_message_alert(b.worker_id, what);
  end if;
  return null;
exception when others then
  return null;
end;
$$;

---------------------------------------------------------------- Who can call what

revoke execute on function public.finish_call(uuid, text), public.call_tidy(), public.is_callee(public.calls),
  public.start_call(uuid, text), public.answer_call(uuid), public.decline_call(uuid), public.end_call(uuid),
  public.send_signal(uuid, text, jsonb), public.call_poll(uuid, bigint) from public, anon, authenticated;
grant execute on function public.start_call(uuid, text), public.answer_call(uuid), public.decline_call(uuid),
  public.end_call(uuid), public.send_signal(uuid, text, jsonb), public.call_poll(uuid, bigint) to authenticated;

commit;
