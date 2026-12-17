-- SiteUnion: phone alerts that open the shift they are about.
-- Run this once in the Supabase SQL Editor (after alerts.sql and proposals.sql). It is safe to run twice.
-- Then paste the new send-alerts.ts into the "bright-task" Edge Function and deploy it (steps are in the chat).
-- Until both are done, alerts keep working exactly as before. They just open the app instead of the shift.

begin;

-- 1. An alert can carry a link. The only form allowed is "shift:" followed by the shift's id.
alter table public.alerts add column if not exists link text;
alter table public.alerts drop constraint if exists alerts_link_check;
alter table public.alerts add constraint alerts_link_check
  check (link is null or link ~ '^shift:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

-- 2. The same two helpers, with a link. The old three-argument ones stay as they are.
create or replace function public.queue_alert(p_user uuid, p_title text, p_body text, p_link text) returns void
language sql security definer set search_path = '' as $$
  insert into public.alerts (user_id, title, body, link)
  select p_user, p_title, p_body, p_link
  where exists (select 1 from public.push_subscriptions where user_id = p_user);
$$;

create or replace function public.queue_team_alert(p_agency uuid, p_title text, p_body text, p_link text) returns void
language sql security definer set search_path = '' as $$
  select public.queue_alert(p.id, p_title, p_body, p_link) from public.profiles p
  where coalesce(p.agency_id, p.id) = p_agency and p.account_type = 'agency';
$$;

-- 3. The sender gets the link along with the words
drop function if exists public.claim_alerts();
create function public.claim_alerts()
returns table (endpoint text, p256dh text, auth text, title text, body text, link text)
language sql security definer set search_path = '' as $$
  delete from public.alerts where created_at < now() - interval '7 days';
  with claimed as (
    update public.alerts a set sent_at = now() where a.sent_at is null
    returning a.user_id, a.title, a.body, a.link, a.created_at
  )
  select s.endpoint, s.p256dh, s.auth, c.title, c.body, c.link
  from claimed c join public.push_subscriptions s on s.user_id = c.user_id
  where c.created_at > now() - interval '1 day';
$$;

revoke execute on function public.queue_alert(uuid, text, text, text), public.queue_team_alert(uuid, text, text, text),
  public.claim_alerts() from public, anon, authenticated;
grant execute on function public.claim_alerts() to service_role;

-- 4. New shift, new booking, cancelled booking and removed booking now point at the shift
create or replace function public.alert_new_shift() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.visibility <> 'public' then return null; end if;
  perform public.queue_alert(w.id, 'New shift: ' || new.role,
    new.location || ' · £' || to_char(new.pay_rate, 'FM990.00') || '/hr · from ' || to_char(new.start_date, 'FMDy FMDD Mon'),
    'shift:' || new.id)
  from public.worker_profiles w
  where new.role = any (w.job_roles)
    and (w.min_rate is null or new.pay_rate >= w.min_rate)
    and not exists (
      select 1 from public.card_kinds k
      where lower(k.name) in (select lower(trim(r)) from unnest(string_to_array(new.requirements, ',')) r)
        and not exists (select 1 from public.documents d
          where d.worker_id = w.id and d.status = 'verified' and lower(d.kind) = lower(k.name)
            and (d.expires_on is null or d.expires_on >= greatest(new.start_date, public.uk_today()))))
    and not exists (select 1 from public.unavailability u
      where u.worker_id = w.id and u.from_date <= new.end_date and u.to_date >= new.start_date)
    and not exists (select 1 from public.bookings b join public.shifts o on o.id = b.shift_id
      where b.worker_id = w.id and b.status = 'booked' and o.start_date <= new.end_date and o.end_date >= new.start_date);
  return null;
end;
$$;

create or replace function public.alert_booking() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  s public.shifts;
  what text;
begin
  if tg_op = 'UPDATE' then
    if new.status = old.status then return null; end if;
  end if;
  select * into s from public.shifts where id = new.shift_id;
  what := s.role || ' in ' || s.location || ', ' || to_char(s.start_date, 'FMDy FMDD Mon');
  if new.status = 'booked' then
    if s.visibility = 'public' then
      perform public.queue_team_alert(s.agency_id, 'New booking', 'Someone joined: ' || what, 'shift:' || s.id);
    end if;
  elsif new.status = 'cancelled' then
    perform public.queue_team_alert(s.agency_id, 'Booking cancelled', 'A place is free again: ' || what, 'shift:' || s.id);
  elsif new.status = 'rejected' then
    perform public.queue_alert(new.worker_id, 'Booking removed', 'Open SiteUnion to see why: ' || what, 'shift:' || s.id);
  end if;
  return null;
end;
$$;

commit;
