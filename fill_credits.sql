-- SiteUnion: agency plans and monthly "fills" (a fill = one worker booking one place).
-- Run once in Supabase: SQL Editor > New query > paste > Run. Run shifts_manage.sql first.
--
-- * Agencies can post as many shifts as they like. Posting never costs anything.
-- * A fill is used the moment a worker books a place (including accepting a direct offer).
-- * The fill comes back when the place reopens: worker cancels, agency removes a worker,
--   or the agency deletes the shift.
-- * Free pilot: 15 fills in 30 days. Starter 25, Growth 75, Enterprise unlimited, per month.
-- * At the limit, NEW bookings pause. Posted shifts stay up. Workers already booked are not affected.
-- * You (the admin) set each agency's plan. Their month runs from the "plan day" you set.

begin;

create table public.plans (
  code text primary key,
  name text not null,
  monthly_fills int,            -- empty means unlimited
  price_pence int not null,
  sort int not null
);
insert into public.plans values
  ('pilot',      'Free 30-day pilot', 15,   0,      1),
  ('starter',    'Starter',           25,   55000,  2),
  ('growth',     'Growth',            75,   85000,  3),
  ('enterprise', 'Enterprise',        null, 150000, 4);
alter table public.plans enable row level security;
revoke all on public.plans from anon, authenticated;

-- Every agency starts on the pilot. The 30 days begin when you approve the agency.
alter table public.profiles
  add column plan text not null default 'pilot' references public.plans (code),
  add column plan_anchor date not null default current_date;
update public.profiles set plan_anchor = public.uk_today() where account_type = 'agency';

create function public.start_pilot_on_approval() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.approved and not old.approved and new.plan = 'pilot' then new.plan_anchor := public.uk_today(); end if;
  return new;
end;
$$;
create trigger start_pilot_on_approval before update of approved on public.profiles
  for each row execute function public.start_pilot_on_approval();

-- Which month a booking was counted in
alter table public.bookings add column fill_cycle date;

create table public.plan_requests (
  id uuid primary key default gen_random_uuid(),
  agency_id uuid not null references public.profiles (id) on delete cascade,
  plan text not null references public.plans (code),
  created_at timestamptz not null default now(),
  handled boolean not null default false
);
alter table public.plan_requests enable row level security;
revoke all on public.plan_requests from anon, authenticated;

-- Where an agency stands: plan, month, fills used. Used is counted from the bookings themselves,
-- so refunds and the monthly reset happen on their own and the number can never drift.
create function public.agency_fill_state(p_agency uuid) returns json
language plpgsql stable security definer set search_path = '' as $$
declare
  pl text; anchor date; today date := public.uk_today();
  p public.plans;
  start date; ends date; n int; expired boolean := false;
  cap int; used int; status text;
begin
  select plan, plan_anchor into pl, anchor from public.profiles where id = p_agency;
  select * into p from public.plans where code = pl;
  if pl = 'pilot' then
    start := anchor; ends := anchor + 30; expired := today >= ends;
  else
    n := (extract(year from age(today, anchor)) * 12 + extract(month from age(today, anchor)))::int;
    start := (anchor + make_interval(months => n))::date;
    if start > today then n := n - 1; start := (anchor + make_interval(months => n))::date; end if;
    ends := (anchor + make_interval(months => n + 1))::date;
  end if;
  cap := case when expired then 0 else p.monthly_fills end;
  select count(*) into used from public.bookings b join public.shifts s on s.id = b.shift_id
  where s.agency_id = p_agency and b.status = 'booked' and b.fill_cycle = start;
  status := case when expired then 'expired'
                 when cap is not null and used >= cap then 'full'
                 when cap is not null and used * 5 >= cap * 4 then 'near'
                 else 'ok' end;
  return json_build_object('plan', pl, 'name', p.name, 'cap', cap, 'used', used, 'status', status,
    'cycle_start', start, 'renews_on', ends, 'price_pence', p.price_pence);
end;
$$;

-- Counts a fill when a place is booked, and stops the booking if the agency is out of fills
create function public.charge_fill() returns trigger
language plpgsql security definer set search_path = '' as $$
declare ag uuid; st json; cap int; used int;
begin
  if new.status = 'booked' and (tg_op = 'INSERT' or old.status is distinct from 'booked') then
    select agency_id into ag from public.shifts where id = new.shift_id;
    perform 1 from public.profiles where id = ag for update;   -- people queue, so the last fill can't be used twice
    st := public.agency_fill_state(ag);
    if st ->> 'status' in ('expired', 'full') then
      raise exception 'This agency isn''t taking new bookings right now.';
    end if;
    new.fill_cycle := (st ->> 'cycle_start')::date;
    cap := (st ->> 'cap')::int; used := (st ->> 'used')::int + 1;
    if cap is not null and used = cap then
      perform public.queue_team_alert(ag, 'All fills used', 'New bookings are paused until you upgrade or your month resets.');
    elsif cap is not null and used = ceil(cap * 0.8) then
      perform public.queue_team_alert(ag, 'Nearly out of fills', used || ' of ' || cap || ' fills used this month.');
    end if;
  end if;
  return new;
end;
$$;
create trigger charge_fill before insert or update of status on public.bookings
  for each row execute function public.charge_fill();

-- Places that are still booked now count against this month
update public.bookings b set fill_cycle = (public.agency_fill_state(s.agency_id) ->> 'cycle_start')::date
from public.shifts s where s.id = b.shift_id and b.status = 'booked' and s.end_date >= public.uk_today();

-- An agency (owner or staff) sees its plan
create function public.my_plan() returns json
language plpgsql stable security definer set search_path = '' as $$
declare ag uuid := public.my_agency(); st json;
begin
  if ag is null then return null; end if;
  st := public.agency_fill_state(ag);
  return json_build_object('state', st,
    'owner', exists (select 1 from public.profiles where id = auth.uid() and agency_id is null),
    'requested', (select plan from public.plan_requests where agency_id = ag and not handled order by created_at desc limit 1),
    'plans', (select json_agg(json_build_object('code', code, 'name', name, 'fills', monthly_fills, 'price_pence', price_pence) order by sort) from public.plans));
end;
$$;

-- Workers learn only which agencies are not taking bookings, so the Book button can say so
create function public.paused_agencies() returns uuid[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(p.id), '{}') from public.profiles p
  where p.account_type = 'agency' and p.agency_id is null and p.approved
    and public.agency_fill_state(p.id) ->> 'status' in ('expired', 'full')
    and exists (select 1 from public.shifts s where s.agency_id = p.id and s.end_date >= public.uk_today() and s.cancelled_at is null);
$$;

-- The owner asks for a plan. You get an alert and set it up yourself.
create function public.request_plan(p_plan text) returns void
language plpgsql security definer set search_path = '' as $$
declare me public.profiles; admin uuid;
begin
  select * into me from public.profiles where id = auth.uid() and account_type = 'agency' and agency_id is null and approved;
  if not found then raise exception 'Only the agency owner can ask for a plan.'; end if;
  if not exists (select 1 from public.plans where code = p_plan and code <> 'pilot') then raise exception 'Unknown plan.'; end if;
  update public.plan_requests set handled = true where agency_id = me.id and not handled;
  insert into public.plan_requests (agency_id, plan) values (me.id, p_plan);
  for admin in select id from public.profiles where is_admin loop
    perform public.queue_alert(admin, 'Plan request', me.full_name || ' wants the ' || (select name from public.plans where code = p_plan) || ' plan.');
  end loop;
end;
$$;

-- Admin only: the list of agencies and their plans
create function public.admin_agencies() returns json
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Admins only.'; end if;
  return (select coalesce(json_agg(json_build_object('id', p.id, 'name', p.full_name, 'email', u.email,
      'state', public.agency_fill_state(p.id), 'anchor', p.plan_anchor, 'approved', p.approved,
      'requested', (select r.plan from public.plan_requests r where r.agency_id = p.id and not r.handled order by r.created_at desc limit 1))
      order by p.full_name), '[]')
    from public.profiles p join auth.users u on u.id = p.id
    where p.account_type = 'agency' and p.agency_id is null);
end;
$$;

-- Admin only: set a plan. Leave the date empty to keep the same billing day.
create function public.admin_set_plan(p_agency uuid, p_plan text, p_anchor date default null) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Admins only.'; end if;
  if not exists (select 1 from public.plans where code = p_plan) then raise exception 'Unknown plan.'; end if;
  update public.profiles set plan = p_plan, plan_anchor = coalesce(p_anchor, plan_anchor)
  where id = p_agency and account_type = 'agency' and agency_id is null;
  if not found then raise exception 'Agency not found.'; end if;
  update public.plan_requests set handled = true where agency_id = p_agency and not handled;
  perform public.queue_team_alert(p_agency, 'Your plan', 'Your plan is now ' || (select name from public.plans where code = p_plan) || '.');
end;
$$;

revoke execute on function public.agency_fill_state(uuid), public.charge_fill(), public.start_pilot_on_approval(),
  public.my_plan(), public.paused_agencies(), public.request_plan(text), public.admin_agencies(),
  public.admin_set_plan(uuid, text, date) from public, anon, authenticated;
grant execute on function public.my_plan(), public.paused_agencies(), public.request_plan(text),
  public.admin_agencies(), public.admin_set_plan(uuid, text, date) to authenticated;

commit;
