-- SiteUnion database setup, step 12: saved workers and direct job offers.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Needs messages.sql and alerts.sql to have been run first.
--
-- Saved workers: an agency keeps a short list of workers it trusts, with a label.
-- Direct offers: an agency offers a shift to one saved worker. The worker accepts or declines.
-- Only when they accept does it become a booking, so it is separate from public shifts.

begin;

---------------------------------------------------------------- Direct shifts stay out of the public list

-- "public" shifts are shown to every eligible worker. A "direct" shift was created when a
-- worker accepted an offer, so only that worker and the agency can see it.
alter table public.shifts add column visibility text not null default 'public'
  check (visibility in ('public', 'direct'));

drop policy "Read shifts" on public.shifts;
create policy "Read shifts" on public.shifts for select to authenticated using (
  agency_id = (select public.my_agency())
  or (
    exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.account_type = 'worker')
    and (
      (visibility = 'public' and cardinality(public.missing_cards(requirements, start_date)) = 0)
      or exists (select 1 from public.bookings b where b.shift_id = shifts.id and b.worker_id = (select auth.uid()))
    )
  )
);

-- A direct shift must not buzz every worker's phone
create or replace function public.alert_new_shift() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.visibility <> 'public' then return null; end if;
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

-- Accepting an offer tells the agency "Offer accepted", so it skips the usual "New booking"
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
      perform public.queue_team_alert(s.agency_id, 'New booking', 'Someone joined: ' || what);
    end if;
  elsif new.status = 'cancelled' then
    perform public.queue_team_alert(s.agency_id, 'Booking cancelled', 'A place is free again: ' || what);
  elsif new.status = 'rejected' then
    perform public.queue_alert(new.worker_id, 'Booking removed', 'Open SiteUnion to see why: ' || what);
  end if;
  return null;
end;
$$;

-- Nobody can join a direct shift from the public list, even by guessing its address
create or replace function public.join_shift(p_shift uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  s public.shifts;
  old_status text;
  missing text[];
begin
  -- Locking makes people queue, so the last place can't be taken twice
  perform 1 from public.profiles where id = me and account_type = 'worker' for update;
  if not found then raise exception 'Only workers can join shifts.'; end if;
  if not exists (select 1 from public.worker_profiles where id = me) then
    raise exception 'Save your profile first.'; end if;
  if not exists (select 1 from public.rtw_declarations where worker_id = me) then
    raise exception 'Confirm your right to work in your Profile first.'; end if;

  select * into s from public.shifts where id = p_shift for update;
  if not found or s.end_date < public.uk_today() or s.visibility <> 'public' then
    raise exception 'This shift is no longer available.'; end if;

  select status into old_status from public.bookings where shift_id = p_shift and worker_id = me;
  if old_status = 'booked' then raise exception 'You have already booked this shift.'; end if;
  if old_status = 'rejected' then raise exception 'The agency has removed you from this shift.'; end if;
  missing := public.missing_cards(s.requirements, s.start_date);
  if cardinality(missing) > 0 then
    raise exception 'You need a verified card first: %', array_to_string(missing, ', '); end if;
  if s.booked >= s.places then raise exception 'Sorry, this shift is now full.'; end if;
  if exists (select 1 from public.bookings b join public.shifts o on o.id = b.shift_id
             where b.worker_id = me and b.status = 'booked' and b.attendance is distinct from 'no_show'
               and o.start_date <= s.end_date and o.end_date >= s.start_date) then
    raise exception 'You already have a shift booked on those dates.'; end if;

  insert into public.bookings (shift_id, worker_id) values (p_shift, me)
  on conflict (shift_id, worker_id)
  do update set status = 'booked', reason = null, booked_at = now(), changed_at = null;
end;
$$;

---------------------------------------------------------------- Who an agency may save or offer work to

-- Workers who are booked on one of the agency's shifts (including ones already worked).
-- This is the same rule that lets an agency see a worker's contact details. Not callable from the app.
create function public.agency_knows(p_agency uuid, p_worker uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_agency is not null and exists (
    select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
    where b.worker_id = p_worker and s.agency_id = p_agency and b.status = 'booked');
$$;

---------------------------------------------------------------- Saved workers

create table public.saved_workers (
  agency_id uuid not null references public.profiles (id) on delete cascade,
  worker_id uuid not null references public.profiles (id) on delete cascade,
  category text not null default 'Favourite'
    check (category in ('Favourite', 'Reliable', 'Banksman', 'Regular', 'Emergency cover')),
  saved_at timestamptz not null default now(),
  primary key (agency_id, worker_id)
);
alter table public.saved_workers enable row level security;
revoke all on public.saved_workers from anon, authenticated;

create function public.save_worker(p_worker uuid, p_category text default 'Favourite') returns void
language plpgsql security definer set search_path = '' as $$
declare agency uuid := public.my_agency();
begin
  if not public.agency_knows(agency, p_worker) then
    raise exception 'You can only save workers who are booked with you.'; end if;
  if p_category not in ('Favourite', 'Reliable', 'Banksman', 'Regular', 'Emergency cover') then
    raise exception 'Choose one of the labels.'; end if;
  if not exists (select 1 from public.saved_workers where agency_id = agency and worker_id = p_worker)
     and (select count(*) from public.saved_workers where agency_id = agency) >= 500 then
    raise exception 'You have saved the maximum number of workers.'; end if;
  insert into public.saved_workers (agency_id, worker_id, category) values (agency, p_worker, p_category)
  on conflict (agency_id, worker_id) do update set category = excluded.category;
  perform public.log_activity('saved a worker as ' || lower(p_category), p_worker);
end;
$$;

create function public.unsave_worker(p_worker uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare agency uuid := public.my_agency();
begin
  if agency is null then raise exception 'Only an approved agency can do this.'; end if;
  delete from public.saved_workers where agency_id = agency and worker_id = p_worker;
end;
$$;

-- Everything an agency may see about one worker it has booked
create function public.worker_overview(p_worker uuid) returns json
language plpgsql stable security definer set search_path = '' as $$
declare agency uuid := public.my_agency();
begin
  if not public.agency_knows(agency, p_worker) then raise exception 'Profile not available.'; end if;
  return json_build_object(
    'worker_id', p_worker,
    'full_name', (select full_name from public.profiles where id = p_worker),
    'email', (select email::text from auth.users where id = p_worker),
    'postcode_area', (select postcode_area from public.worker_profiles where id = p_worker),
    'job_roles', (select job_roles from public.worker_profiles where id = p_worker),
    'travel_miles', (select travel_miles from public.worker_profiles where id = p_worker),
    'member_since', (select (created_at at time zone 'Europe/London')::date from public.profiles where id = p_worker),
    'score', (select to_json(r) from public.reliability(p_worker) r),
    'cards', (select coalesce(json_agg(json_build_object('kind', d.kind, 'expires_on', d.expires_on) order by d.kind), '[]')
              from public.documents d where d.worker_id = p_worker and d.status = 'verified'
                and (d.expires_on is null or d.expires_on >= public.uk_today())),
    -- Days they can't work in the next 30 days
    'days_off', (select coalesce(json_agg(json_build_object('from_date', u.from_date, 'to_date', u.to_date) order by u.from_date), '[]')
                 from public.unavailability u where u.worker_id = p_worker
                   and u.to_date >= public.uk_today() and u.from_date <= public.uk_today() + 30),
    -- Only this agency's own shifts
    'next_shift', (select json_build_object('role', s.role, 'location', s.location,
                          'start_date', s.start_date, 'end_date', s.end_date)
                   from public.bookings b join public.shifts s on s.id = b.shift_id
                   where b.worker_id = p_worker and s.agency_id = agency and b.status = 'booked'
                     and b.attendance is null and s.end_date >= public.uk_today()
                   order by s.start_date limit 1),
    'with_you', json_build_object(
      'booked', (select count(*)::int from public.bookings x join public.shifts sx on sx.id = x.shift_id
                 where x.worker_id = p_worker and sx.agency_id = agency and x.status = 'booked'),
      'completed', (select count(*)::int from public.attendance_records r
                    join public.bookings x on x.id = r.booking_id join public.shifts sx on sx.id = x.shift_id
                    where r.worker_id = p_worker and sx.agency_id = agency and r.kind = 'completed'),
      'no_shows', (select count(*)::int from public.attendance_records r
                   join public.bookings x on x.id = r.booking_id join public.shifts sx on sx.id = x.shift_id
                   where r.worker_id = p_worker and sx.agency_id = agency and r.kind = 'no_show'),
      'late_cancels', (select count(*)::int from public.attendance_records r
                       join public.bookings x on x.id = r.booking_id join public.shifts sx on sx.id = x.shift_id
                       where r.worker_id = p_worker and sx.agency_id = agency and r.kind = 'late_cancel'
                         and (r.emergency is null or r.emergency = 'declined'))),
    -- Dates and outcomes only, so one agency can't see another agency's details
    'history', (select json_agg(h) from (
                  select (created_at at time zone 'Europe/London')::date as day, kind, emergency
                  from public.attendance_records where worker_id = p_worker
                  order by created_at desc limit 10) h),
    'saved', (select category from public.saved_workers where agency_id = agency and worker_id = p_worker),
    -- A booking to message them about
    'message_booking', (select b.id from public.bookings b join public.shifts s on s.id = b.shift_id
                        where b.worker_id = p_worker and s.agency_id = agency and b.status = 'booked'
                        order by (s.end_date >= public.uk_today()) desc, s.start_date desc limit 1));
end;
$$;

-- The saved list. Workers who are no longer booked with the agency drop out until they are again.
create function public.saved_workers() returns json
language plpgsql stable security definer set search_path = '' as $$
declare agency uuid := public.my_agency();
begin
  if agency is null then raise exception 'Only an approved agency can do this.'; end if;
  return (select coalesce(json_agg(x order by x.saved_at desc), '[]') from (
    select sw.worker_id, p.full_name, sw.category, sw.saved_at,
      w.postcode_area, w.job_roles,
      (select to_json(r) from public.reliability(sw.worker_id) r) as score,
      (select json_build_object('role', s.role, 'location', s.location, 'start_date', s.start_date)
         from public.bookings b join public.shifts s on s.id = b.shift_id
         where b.worker_id = sw.worker_id and s.agency_id = agency and b.status = 'booked'
           and b.attendance is null and s.end_date >= public.uk_today()
         order by s.start_date limit 1) as next_shift,
      (select coalesce(json_agg(json_build_object('from_date', u.from_date, 'to_date', u.to_date) order by u.from_date), '[]')
         from public.unavailability u where u.worker_id = sw.worker_id
           and u.to_date >= public.uk_today() and u.from_date <= public.uk_today() + 30) as days_off
    from public.saved_workers sw
    join public.profiles p on p.id = sw.worker_id
    left join public.worker_profiles w on w.id = sw.worker_id
    where sw.agency_id = agency and public.agency_knows(agency, sw.worker_id)) x);
end;
$$;

-- The extra facts on the booking profile now also say who it is and whether they're saved
create or replace function public.worker_profile(p_booking uuid) returns json
language plpgsql stable security definer set search_path = '' as $$
declare
  agency uuid := public.my_agency();
  who uuid;
  info json;
begin
  select b.worker_id into who from public.bookings b
  join public.shifts s on s.id = b.shift_id
  where b.id = p_booking and s.agency_id = agency and b.status = 'booked';
  if who is null then raise exception 'Profile not available.'; end if;
  info := public.worker_overview(who);
  return json_build_object(
    'worker_id', who,
    'travel_miles', info->'travel_miles',
    'member_since', info->'member_since',
    'with_you', info->'with_you',
    'saved', info->'saved');
end;
$$;

---------------------------------------------------------------- Direct offers

create table public.proposals (
  id uuid primary key default gen_random_uuid(),
  agency_id uuid not null references public.profiles (id) on delete cascade,
  worker_id uuid not null references public.profiles (id) on delete cascade,
  sent_by uuid references public.profiles (id) on delete set null,
  role text not null check (role in ('Labourer','Banksman','Traffic marshal',
    'Skilled trade','Plant operator','Supervisor','Site manager')),
  client_name text not null check (char_length(client_name) between 1 and 100),
  location text not null check (char_length(location) between 1 and 100),
  pay_rate numeric(5,2) not null check (pay_rate > 0 and pay_rate <= 200),
  pay_frequency text not null check (pay_frequency in ('Weekly','Fortnightly','Monthly')),
  job_type text not null check (job_type in ('Temporary','Permanent')),
  start_date date not null,
  end_date date not null,
  hours text not null check (char_length(hours) between 1 and 100),
  requirements text not null check (char_length(requirements) between 1 and 500),
  duties text not null check (char_length(duties) between 1 and 1000),
  safety_risks text not null check (char_length(safety_risks) between 1 and 1000),
  expenses text not null check (char_length(expenses) between 1 and 500),
  note text check (note is null or char_length(note) <= 500),
  status text not null default 'pending' check (status in ('pending', 'accepted', 'declined', 'withdrawn')),
  reply text check (reply is null or char_length(reply) <= 300),
  shift_id uuid references public.shifts (id) on delete set null,
  created_at timestamptz not null default now(),
  responded_at timestamptz,
  check (end_date >= start_date)
);
create index proposals_by_worker on public.proposals (worker_id, status);
create index proposals_by_agency on public.proposals (agency_id, created_at desc);
alter table public.proposals enable row level security;
revoke all on public.proposals from anon, authenticated;

-- Send an offer. The days are checked first, so nobody is offered work they can't do.
create function public.send_proposal(
  p_worker uuid, p_role text, p_client_name text, p_location text, p_pay_rate numeric,
  p_pay_frequency text, p_job_type text, p_start_date date, p_end_date date, p_hours text,
  p_requirements text, p_duties text, p_safety_risks text, p_expenses text, p_note text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  agency uuid := public.my_agency();
  clash record;
  new_id uuid;
  who text;
begin
  if not public.agency_knows(agency, p_worker) then
    raise exception 'You can only offer work to workers who are booked with you.'; end if;
  if p_start_date is null or p_end_date is null then raise exception 'Choose the dates.'; end if;
  if p_start_date < public.uk_today() then raise exception 'The start date has already passed.'; end if;
  if p_end_date < p_start_date then raise exception 'The end date is before the start date.'; end if;
  if (select count(*) from public.proposals where agency_id = agency and created_at > now() - interval '1 day') >= 20 then
    raise exception 'You have sent a lot of offers today. Please try again tomorrow.'; end if;

  select u.from_date, u.to_date into clash from public.unavailability u
  where u.worker_id = p_worker and u.from_date <= p_end_date and u.to_date >= p_start_date
  order by u.from_date limit 1;
  if found then
    raise exception 'They have said they can''t work on % to %. Choose other dates.',
      to_char(greatest(clash.from_date, p_start_date), 'FMDD Mon'),
      to_char(least(clash.to_date, p_end_date), 'FMDD Mon');
  end if;
  if exists (select 1 from public.bookings b join public.shifts o on o.id = b.shift_id
             where b.worker_id = p_worker and b.status = 'booked' and b.attendance is distinct from 'no_show'
               and o.start_date <= p_end_date and o.end_date >= p_start_date) then
    raise exception 'They already have a shift booked on those dates.'; end if;
  if exists (select 1 from public.proposals x where x.worker_id = p_worker and x.agency_id = agency
             and x.status = 'pending' and x.start_date >= public.uk_today()
             and x.start_date <= p_end_date and x.end_date >= p_start_date) then
    raise exception 'You already have an open offer to them on those dates.'; end if;

  begin
    insert into public.proposals (agency_id, worker_id, sent_by, role, client_name, location, pay_rate,
      pay_frequency, job_type, start_date, end_date, hours, requirements, duties, safety_risks, expenses, note)
    values (agency, p_worker, auth.uid(), p_role, trim(p_client_name), trim(p_location), p_pay_rate,
      p_pay_frequency, p_job_type, p_start_date, p_end_date, trim(p_hours), trim(p_requirements),
      trim(p_duties), trim(p_safety_risks), trim(p_expenses), nullif(trim(coalesce(p_note, '')), ''))
    returning id into new_id;
  exception when check_violation or not_null_violation then
    raise exception 'Please check the details and try again.';
  end;

  select full_name into who from public.profiles where id = agency;
  perform public.queue_alert(p_worker, 'Job offer from ' || who,
    p_role || ' · ' || p_location || ' · £' || to_char(p_pay_rate, 'FM990.00') || '/hr · from '
    || to_char(p_start_date, 'FMDy FMDD Mon'));
  perform public.log_activity('sent a job offer: ' || p_role || ', ' || p_location, p_worker);
  return new_id;
end;
$$;

-- The worker says yes: the offer turns into a booking straight away
create function public.accept_proposal(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  pr public.proposals;
  missing text[];
  sid uuid;
begin
  perform 1 from public.profiles where id = me and account_type = 'worker' for update;
  if not found then raise exception 'Only workers can accept offers.'; end if;
  select * into pr from public.proposals where id = p_id and worker_id = me for update;
  if not found then raise exception 'Offer not found.'; end if;
  if pr.status <> 'pending' then raise exception 'This offer is no longer open.'; end if;
  if pr.start_date < public.uk_today() then raise exception 'This offer has expired.'; end if;
  if not exists (select 1 from public.worker_profiles where id = me) then
    raise exception 'Save your profile first.'; end if;
  if not exists (select 1 from public.rtw_declarations where worker_id = me) then
    raise exception 'Confirm your right to work in your Profile first.'; end if;
  missing := public.missing_cards(pr.requirements, pr.start_date);
  if cardinality(missing) > 0 then
    raise exception 'You need a verified card first: %', array_to_string(missing, ', '); end if;
  if exists (select 1 from public.bookings b join public.shifts o on o.id = b.shift_id
             where b.worker_id = me and b.status = 'booked' and b.attendance is distinct from 'no_show'
               and o.start_date <= pr.end_date and o.end_date >= pr.start_date) then
    raise exception 'You already have a shift booked on those dates.'; end if;

  insert into public.shifts (agency_id, role, client_name, location, pay_rate, pay_frequency, job_type,
    start_date, end_date, hours, places, requirements, duties, safety_risks, expenses, visibility)
  values (pr.agency_id, pr.role, pr.client_name, pr.location, pr.pay_rate, pr.pay_frequency, pr.job_type,
    pr.start_date, pr.end_date, pr.hours, 1, pr.requirements, pr.duties, pr.safety_risks, pr.expenses, 'direct')
  returning id into sid;
  insert into public.bookings (shift_id, worker_id) values (sid, me);
  update public.proposals set status = 'accepted', shift_id = sid, responded_at = now() where id = p_id;

  perform public.queue_team_alert(pr.agency_id, 'Offer accepted',
    (select full_name from public.profiles where id = me) || ' accepted: ' || pr.role || ' in '
    || pr.location || ', ' || to_char(pr.start_date, 'FMDy FMDD Mon'));
end;
$$;

create function public.decline_proposal(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare pr public.proposals;
begin
  update public.proposals set status = 'declined', reply = nullif(left(trim(coalesce(p_reason, '')), 300), ''),
    responded_at = now()
  where id = p_id and worker_id = auth.uid() and status = 'pending'
  returning * into pr;
  if not found then raise exception 'Offer not found.'; end if;
  perform public.queue_team_alert(pr.agency_id, 'Offer declined',
    (select full_name from public.profiles where id = pr.worker_id) || ' declined: ' || pr.role || ' in '
    || pr.location || ', ' || to_char(pr.start_date, 'FMDy FMDD Mon'));
end;
$$;

-- The agency takes an offer back while it is still open
create function public.withdraw_proposal(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.proposals set status = 'withdrawn', responded_at = now()
  where id = p_id and agency_id = public.my_agency() and status = 'pending';
  if not found then raise exception 'Offer not found.'; end if;
end;
$$;

-- A worker's own offers: open ones, and answered ones from the last 30 days
create function public.my_proposals()
returns table (id uuid, agency_name text, role text, client_name text, location text, pay_rate numeric,
  pay_frequency text, job_type text, start_date date, end_date date, hours text, requirements text,
  duties text, safety_risks text, expenses text, note text, status text, reply text,
  created_at timestamptz, responded_at timestamptz, missing text[])
language sql stable security definer set search_path = '' as $$
  select x.id, a.full_name, x.role, x.client_name, x.location, x.pay_rate, x.pay_frequency, x.job_type,
    x.start_date, x.end_date, x.hours, x.requirements, x.duties, x.safety_risks, x.expenses, x.note,
    case when x.status = 'pending' and x.start_date < public.uk_today() then 'expired' else x.status end,
    x.reply, x.created_at, x.responded_at,
    case when x.status = 'pending' then public.missing_cards(x.requirements, x.start_date) end
  from public.proposals x join public.profiles a on a.id = x.agency_id
  where x.worker_id = auth.uid()
    and (x.status = 'pending' or (x.status in ('accepted', 'declined') and x.responded_at > now() - interval '30 days'))
  order by (x.status = 'pending' and x.start_date >= public.uk_today()) desc, x.created_at desc;
$$;

-- The agency's view of the offers it has sent
create function public.agency_proposals()
returns table (id uuid, worker_id uuid, worker_name text, sent_by_name text, role text, location text,
  pay_rate numeric, start_date date, end_date date, status text, reply text,
  created_at timestamptz, responded_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select x.id, x.worker_id, w.full_name, s.full_name, x.role, x.location, x.pay_rate, x.start_date, x.end_date,
    case when x.status = 'pending' and x.start_date < public.uk_today() then 'expired' else x.status end,
    x.reply, x.created_at, x.responded_at
  from public.proposals x
  join public.profiles w on w.id = x.worker_id
  left join public.profiles s on s.id = x.sent_by
  where x.agency_id = public.my_agency() and x.status <> 'withdrawn'
    and (x.status = 'pending' or x.created_at > now() - interval '60 days')
  order by (x.status = 'pending' and x.start_date >= public.uk_today()) desc, x.created_at desc;
$$;

---------------------------------------------------------------- Who can call what

revoke execute on function public.agency_knows(uuid, uuid), public.save_worker(uuid, text),
  public.unsave_worker(uuid), public.worker_overview(uuid), public.saved_workers(),
  public.worker_profile(uuid),
  public.send_proposal(uuid, text, text, text, numeric, text, text, date, date, text, text, text, text, text, text),
  public.accept_proposal(uuid), public.decline_proposal(uuid, text), public.withdraw_proposal(uuid),
  public.my_proposals(), public.agency_proposals() from public, anon, authenticated;
grant execute on function public.save_worker(uuid, text), public.unsave_worker(uuid),
  public.worker_overview(uuid), public.saved_workers(), public.worker_profile(uuid),
  public.send_proposal(uuid, text, text, text, numeric, text, text, date, date, text, text, text, text, text, text),
  public.accept_proposal(uuid), public.decline_proposal(uuid, text), public.withdraw_proposal(uuid),
  public.my_proposals(), public.agency_proposals() to authenticated;

commit;
