-- SiteUnion database setup, step 11: messages and worker profiles.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Needs more_features.sql to have been run first. Phone alerts for new messages also
-- need alerts.sql, but messages work without it.
--
-- Rules:
--  * A conversation belongs to one booking. The worker and the agency's team (owner and staff)
--    can both write while the shift is booked.
--  * Nobody can message a stranger. There is no way to start a conversation without a booking.
--  * If a booking is cancelled or rejected, the worker can still read the conversation but
--    nobody can reply, and the agency can no longer see it (their view of the worker closes).
--  * Text only. No files or photos, so nobody can send documents or ID through it.

begin;

create table public.messages (
  id bigint generated always as identity primary key,
  booking_id uuid not null references public.bookings (id) on delete cascade,
  sender_id uuid not null references public.profiles (id) on delete cascade,
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index messages_by_booking on public.messages (booking_id, id);

-- How far each person has read in each conversation, so unread messages can be counted
create table public.message_reads (
  booking_id uuid not null references public.bookings (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  last_read bigint not null,
  primary key (booking_id, user_id)
);

-- Nobody can read or change these tables directly. Everything goes through the functions below.
alter table public.messages enable row level security;
alter table public.message_reads enable row level security;
revoke all on public.messages, public.message_reads from anon, authenticated;

---------------------------------------------------------------- The conversations list

create function public.my_threads()
returns table (booking_id uuid, role text, location text, start_date date, end_date date,
               other_name text, last_body text, last_at timestamptz, last_mine boolean,
               unread int, can_reply boolean)
language sql stable security definer set search_path = '' as $$
  with mine as (
    select b.id as booking_id, b.worker_id, b.status, s.role, s.location, s.start_date, s.end_date,
           case when b.worker_id = auth.uid() then a.full_name else w.full_name end as other_name
    from public.bookings b
    join public.shifts s on s.id = b.shift_id
    join public.profiles a on a.id = s.agency_id
    join public.profiles w on w.id = b.worker_id
    -- A worker sees their own bookings. The agency sees only shifts that are still booked.
    where b.worker_id = auth.uid()
       or (s.agency_id = public.my_agency() and b.status = 'booked')
  )
  select m.booking_id, m.role, m.location, m.start_date, m.end_date, m.other_name,
         l.body, l.created_at, l.sender_id = auth.uid(),
         -- Only what the other side wrote counts as unread
         (select count(*)::int from public.messages x
          where x.booking_id = m.booking_id and x.id > coalesce(r.last_read, 0)
            and case when m.worker_id = auth.uid() then x.sender_id <> m.worker_id
                     else x.sender_id = m.worker_id end),
         m.status = 'booked'
  from mine m
  join lateral (select x.body, x.created_at, x.sender_id from public.messages x
                where x.booking_id = m.booking_id order by x.id desc limit 1) l on true
  left join public.message_reads r on r.booking_id = m.booking_id and r.user_id = auth.uid()
  order by l.created_at desc;
$$;

---------------------------------------------------------------- One conversation

-- Opens a conversation and marks it read for the person who opened it
create function public.thread(p_booking uuid) returns json
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  b public.bookings;
  s public.shifts;
  is_worker boolean;
  is_team boolean;
  newest bigint;
begin
  if me is null then raise exception 'Log in first.'; end if;
  select * into b from public.bookings where id = p_booking;
  if not found then raise exception 'Conversation not found.'; end if;
  select * into s from public.shifts where id = b.shift_id;
  is_worker := b.worker_id = me;
  is_team := coalesce(s.agency_id = public.my_agency(), false) and b.status = 'booked';
  if not is_worker and not is_team then raise exception 'Conversation not found.'; end if;

  select max(id) into newest from public.messages where booking_id = p_booking;
  if newest is not null then
    insert into public.message_reads (booking_id, user_id, last_read) values (p_booking, me, newest)
    on conflict (booking_id, user_id)
    do update set last_read = greatest(public.message_reads.last_read, excluded.last_read);
  end if;

  return json_build_object(
    'other_name', (select full_name from public.profiles where id = case when is_worker then s.agency_id else b.worker_id end),
    'role', s.role, 'location', s.location, 'start_date', s.start_date, 'end_date', s.end_date,
    'can_reply', b.status = 'booked',
    -- The latest 200, oldest first
    'messages', coalesce((
      select json_agg(m order by m.id) from (
        select x.id, x.sender_id = me as mine, p.full_name as name, x.body, x.created_at as at
        from public.messages x join public.profiles p on p.id = x.sender_id
        where x.booking_id = p_booking order by x.id desc limit 200) m), '[]'::json));
end;
$$;

create function public.send_message(p_booking uuid, p_body text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  b public.bookings;
  s public.shifts;
  words text := trim(coalesce(p_body, ''));
  newest bigint;
begin
  if me is null then raise exception 'Log in first.'; end if;
  select * into b from public.bookings where id = p_booking;
  if not found then raise exception 'Conversation not found.'; end if;
  select * into s from public.shifts where id = b.shift_id;
  if b.worker_id <> me and not coalesce(s.agency_id = public.my_agency(), false) then
    raise exception 'Conversation not found.';
  end if;
  if b.status <> 'booked' then
    raise exception 'This shift is no longer booked, so you can''t send messages about it.';
  end if;
  if char_length(words) not between 1 and 1000 then
    raise exception 'Write a message of up to 1000 characters.';
  end if;
  -- Stops a flood
  if (select count(*) from public.messages where sender_id = me and created_at > now() - interval '1 minute') >= 20 then
    raise exception 'You are sending messages very quickly. Please wait a minute.';
  end if;

  insert into public.messages (booking_id, sender_id, body) values (p_booking, me, words) returning id into newest;
  insert into public.message_reads (booking_id, user_id, last_read) values (p_booking, me, newest)
  on conflict (booking_id, user_id)
  do update set last_read = greatest(public.message_reads.last_read, excluded.last_read);
end;
$$;

---------------------------------------------------------------- Phone alerts for messages

-- One alert, and not another for the same conversation within two minutes
create function public.queue_message_alert(p_user uuid, p_body text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.alerts where user_id = p_user and title = 'New message'
                 and body = p_body and created_at > now() - interval '2 minutes') then
    perform public.queue_alert(p_user, 'New message', p_body);
  end if;
end;
$$;

-- The alert says who and which shift, never what was written. A problem here must never stop a message.
create function public.alert_message() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  b public.bookings;
  s public.shifts;
  who text;
  what text;
begin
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
create trigger alert_message after insert on public.messages
  for each row execute function public.alert_message();

---------------------------------------------------------------- A worker's profile, for the agency they are booked with

-- Extra facts for the profile screen. The agency must have this worker booked on one of its shifts.
create function public.worker_profile(p_booking uuid) returns json
language plpgsql stable security definer set search_path = '' as $$
declare
  agency uuid := public.my_agency();
  who uuid;
begin
  select b.worker_id into who from public.bookings b
  join public.shifts s on s.id = b.shift_id
  where b.id = p_booking and s.agency_id = agency and b.status = 'booked';
  if who is null then raise exception 'Profile not available.'; end if;
  return json_build_object(
    'travel_miles', (select travel_miles from public.worker_profiles where id = who),
    'member_since', (select (created_at at time zone 'Europe/London')::date from public.profiles where id = who),
    -- Only this agency's own history with them
    'with_you', json_build_object(
      'booked', (select count(*)::int from public.bookings x join public.shifts sx on sx.id = x.shift_id
                 where x.worker_id = who and sx.agency_id = agency and x.status = 'booked'),
      'completed', (select count(*)::int from public.attendance_records r
                    join public.bookings x on x.id = r.booking_id join public.shifts sx on sx.id = x.shift_id
                    where r.worker_id = who and sx.agency_id = agency and r.kind = 'completed'),
      'no_shows', (select count(*)::int from public.attendance_records r
                   join public.bookings x on x.id = r.booking_id join public.shifts sx on sx.id = x.shift_id
                   where r.worker_id = who and sx.agency_id = agency and r.kind = 'no_show'),
      'late_cancels', (select count(*)::int from public.attendance_records r
                       join public.bookings x on x.id = r.booking_id join public.shifts sx on sx.id = x.shift_id
                       where r.worker_id = who and sx.agency_id = agency and r.kind = 'late_cancel'
                         and (r.emergency is null or r.emergency = 'declined'))));
end;
$$;

---------------------------------------------------------------- Who can call what

revoke execute on function public.my_threads(), public.thread(uuid), public.send_message(uuid, text),
  public.queue_message_alert(uuid, text), public.worker_profile(uuid) from public, anon, authenticated;
grant execute on function public.my_threads(), public.thread(uuid), public.send_message(uuid, text),
  public.worker_profile(uuid) to authenticated;

commit;
