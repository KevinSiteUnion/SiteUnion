-- SiteUnion database setup, step 10: phone alerts.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Needs more_features.sql to have been run first.

begin;

-- Lets the database tell the sender there is something to send
create extension if not exists pg_net with schema extensions;

-- The sender's signing keys. It makes them itself; nobody else can read them.
create table public.push_keys (
  id boolean primary key default true check (id),
  public_key text not null,
  private_key text not null
);
alter table public.push_keys enable row level security;
revoke all on public.push_keys from anon, authenticated;
grant select, insert on public.push_keys to service_role;

-- One row for each phone or computer that has alerts turned on.
-- Only the real push services of Apple, Google, Microsoft and Mozilla are accepted.
create table public.push_subscriptions (
  endpoint text primary key check (char_length(endpoint) <= 1000 and endpoint ~
    '^https://([a-z0-9-]+\.)*(push\.apple\.com|fcm\.googleapis\.com|notify\.windows\.com|push\.services\.mozilla\.com)(:443)?/'),
  user_id uuid not null references public.profiles (id) on delete cascade,
  p256dh text not null check (char_length(p256dh) <= 200),
  auth text not null check (char_length(auth) <= 100),
  created_at timestamptz not null default now()
);
alter table public.push_subscriptions enable row level security;
revoke all on public.push_subscriptions from anon, authenticated;
grant select, delete on public.push_subscriptions to service_role;

-- Alerts waiting to be sent
create table public.alerts (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  title text not null,
  body text not null,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);
alter table public.alerts enable row level security;
revoke all on public.alerts from anon, authenticated;

create function public.push_ready() returns boolean
language sql immutable set search_path = '' as $$ select true $$;

create function public.save_push(p_endpoint text, p_p256dh text, p_auth text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Log in first.'; end if;
  -- The same phone used with another account moves to that account
  insert into public.push_subscriptions (endpoint, user_id, p256dh, auth)
  values (p_endpoint, auth.uid(), p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth;
  delete from public.push_subscriptions where endpoint in (
    select endpoint from public.push_subscriptions where user_id = auth.uid()
    order by created_at desc offset 10);
end;
$$;

create function public.remove_push(p_endpoint text) returns void
language sql security definer set search_path = '' as $$
  delete from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid();
$$;

-- Nothing is queued for people who haven't turned alerts on
create function public.queue_alert(p_user uuid, p_title text, p_body text) returns void
language sql security definer set search_path = '' as $$
  insert into public.alerts (user_id, title, body)
  select p_user, p_title, p_body
  where exists (select 1 from public.push_subscriptions where user_id = p_user);
$$;

-- An agency's owner and staff
create function public.queue_team_alert(p_agency uuid, p_title text, p_body text) returns void
language sql security definer set search_path = '' as $$
  select public.queue_alert(p.id, p_title, p_body) from public.profiles p
  where coalesce(p.agency_id, p.id) = p_agency and p.account_type = 'agency';
$$;

create function public.test_alert() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.alerts where user_id = auth.uid() and title = 'Alerts are working'
             and created_at > now() - interval '20 seconds') then
    raise exception 'Wait a few seconds before trying again.'; end if;
  perform public.queue_alert(auth.uid(), 'Alerts are working', 'This is a test from SiteUnion.');
end;
$$;

-- The sender takes everything waiting, so nothing is sent twice. Anything over a day old is dropped.
create function public.claim_alerts()
returns table (endpoint text, p256dh text, auth text, title text, body text)
language sql security definer set search_path = '' as $$
  delete from public.alerts where created_at < now() - interval '7 days';
  with claimed as (
    update public.alerts a set sent_at = now() where a.sent_at is null
    returning a.user_id, a.title, a.body, a.created_at
  )
  select s.endpoint, s.p256dh, s.auth, c.title, c.body
  from claimed c join public.push_subscriptions s on s.user_id = c.user_id
  where c.created_at > now() - interval '1 day';
$$;

-- Wake the sender. A problem here must never stop a booking.
create function public.wake_sender() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.alerts where sent_at is null and created_at > now() - interval '1 minute') then
    perform net.http_post(url := 'https://uspkpccqkyuqxuzvdxcl.supabase.co/functions/v1/bright-task', body := '{}'::jsonb);
  end if;
  return null;
exception when others then
  return null;
end;
$$;
create trigger wake_sender after insert on public.alerts
  for each statement execute function public.wake_sender();

---------------------------------------------------------------- What sends an alert

create function public.alert_booking() returns trigger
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
    perform public.queue_team_alert(s.agency_id, 'New booking', 'Someone joined: ' || what);
  elsif new.status = 'cancelled' then
    perform public.queue_team_alert(s.agency_id, 'Booking cancelled', 'A place is free again: ' || what);
  elsif new.status = 'rejected' then
    perform public.queue_alert(new.worker_id, 'Booking removed', 'Open SiteUnion to see why: ' || what);
  end if;
  return null;
end;
$$;
create trigger alert_booking after insert or update of status on public.bookings
  for each row execute function public.alert_booking();

-- A new shift alerts workers it suits: their job role, at or above their rate, cards held,
-- and no booking or day off on those dates
create function public.alert_new_shift() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform public.queue_alert(w.id, 'New shift: ' || new.role,
    new.location || ' · £' || to_char(new.pay_rate, 'FM990.00') || '/hr · from ' || to_char(new.start_date, 'FMDy FMDD Mon'))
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
create trigger alert_new_shift after insert on public.shifts
  for each row execute function public.alert_new_shift();

create function public.alert_document() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    perform public.queue_alert(p.id, 'Card to check', 'A new upload is waiting for you.')
    from public.profiles p where p.is_admin;
  elsif new.status <> old.status and new.status = 'verified' then
    perform public.queue_alert(new.worker_id, 'Card verified', new.kind);
  elsif new.status <> old.status and new.status = 'rejected' then
    perform public.queue_alert(new.worker_id, 'Card not accepted', 'Open SiteUnion to see why: ' || new.kind);
  end if;
  return null;
end;
$$;
create trigger alert_document after insert or update of status on public.documents
  for each row execute function public.alert_document();

create function public.alert_no_show() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.kind = 'no_show' then
    perform public.queue_alert(new.worker_id, 'Marked as not turning up', 'Open SiteUnion if that''s wrong.');
  end if;
  return null;
end;
$$;
create trigger alert_no_show after insert on public.attendance_records
  for each row execute function public.alert_no_show();

---------------------------------------------------------------- Who can call what

revoke execute on function public.push_ready(), public.save_push(text, text, text), public.remove_push(text),
  public.queue_alert(uuid, text, text), public.queue_team_alert(uuid, text, text), public.test_alert(),
  public.claim_alerts() from public, anon, authenticated;
grant execute on function public.push_ready(), public.save_push(text, text, text), public.remove_push(text),
  public.test_alert() to authenticated;
grant execute on function public.claim_alerts() to service_role;

commit;
