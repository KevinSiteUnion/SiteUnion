-- SiteUnion: alerts that say who. "Test Agency sent you a message", "Missed call from Test Agency".
-- Also lets the app's bell say "2 missed calls from Test Agency" instead of "2 new messages".
-- Run once in the Supabase SQL Editor (after chat_calls.sql and chat_files.sql). Safe to run twice.
-- Alerts never contain what was written, only who and which shift.

begin;

-- 1. The message alert helper, now with its own title. (The old two-argument one stays.)
create or replace function public.queue_message_alert(p_user uuid, p_title text, p_body text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.alerts where user_id = p_user and title = p_title
                 and body = p_body and created_at > now() - interval '2 minutes') then
    perform public.queue_alert(p_user, p_title, p_body);
  end if;
end;
$$;
revoke execute on function public.queue_message_alert(uuid, text, text) from public, anon, authenticated;

-- 2. Messages and missed calls say who they are from
create or replace function public.alert_message() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  b public.bookings;
  s public.shifts;
  who text;
  title text;
  what text;
begin
  -- A finished call is just a line in the chat. Only a missed call needs an alert.
  if new.call_result is not null and new.call_result <> 'missed' then return null; end if;
  select * into b from public.bookings where id = new.booking_id;
  select * into s from public.shifts where id = b.shift_id;
  select full_name into who from public.profiles where id = new.sender_id;
  title := case when new.call_result = 'missed' then 'Missed call from ' || who else who || ' sent you a message' end;
  what := s.role || ' in ' || s.location || ', ' || to_char(s.start_date, 'FMDy FMDD Mon');
  if new.sender_id = b.worker_id then
    perform public.queue_message_alert(p.id, title, what) from public.profiles p
    where coalesce(p.agency_id, p.id) = s.agency_id and p.account_type = 'agency';
  else
    perform public.queue_message_alert(b.worker_id, title, what);
  end if;
  return null;
exception when others then
  return null;
end;
$$;

-- 3. How many unread missed calls there are from each person, so the bell can say so
create or replace function public.my_unread_calls()
returns table (other_id uuid, missed int)
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  mine uuid := public.my_agency();
  as_worker boolean := exists (select 1 from public.profiles where id = auth.uid() and account_type = 'worker');
begin
  if not as_worker and mine is null then return; end if;
  return query
  select case when as_worker then sm.agency_id else bm.worker_id end, count(*)::int
  from public.messages m
  join public.bookings bm on bm.id = m.booking_id
  join public.shifts sm on sm.id = bm.shift_id
  where m.call_result = 'missed'
    and ((as_worker and bm.worker_id = me and m.sender_id <> me) or (not as_worker and sm.agency_id = mine and m.sender_id = bm.worker_id))
    and m.id > coalesce((select r.last_id from public.chat_reads r
                         where r.user_id = me and r.agency_id = sm.agency_id and r.worker_id = bm.worker_id), 0)
  group by 1;
end;
$$;
revoke execute on function public.my_unread_calls() from public, anon;
grant execute on function public.my_unread_calls() to authenticated;

commit;
