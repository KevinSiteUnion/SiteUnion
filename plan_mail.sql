-- SiteUnion: plan requests come to you by email, with a button to send the invoice or set the plan.
-- Run once in Supabase: SQL Editor > New query > paste > Run. Safe to run twice.
-- Needs fill_credits.sql and alert_links.sql first. The emails are sent by the "plan-mail" Edge Function.

begin;

-- Which requests you have already been emailed about
alter table public.plan_requests add column if not exists emailed_at timestamptz;

-- Every invoice sent. Only the server can read or write these.
create table if not exists public.invoices (
  number int generated always as identity primary key,
  agency_id uuid references public.profiles (id) on delete set null,
  agency_name text not null,
  agency_email text not null,
  plan text not null references public.plans (code),
  amount_pence int not null check (amount_pence > 0),
  issued_on date not null default public.uk_today(),
  due_on date not null default public.uk_today() + 7,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);
create index if not exists invoices_agency_id_idx on public.invoices (agency_id);
alter table public.invoices enable row level security;
revoke all on public.invoices from anon, authenticated;
grant select, insert, update, delete on public.invoices to service_role;

-- Alerts can now also open one agency's plan
alter table public.alerts drop constraint if exists alerts_link_check;
alter table public.alerts add constraint alerts_link_check
  check (link is null or link ~ '^(shift|plan):[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

-- The same as before, but tapping your phone alert opens that agency
create or replace function public.request_plan(p_plan text) returns void
language plpgsql security definer set search_path = '' as $$
declare me public.profiles; admin uuid;
begin
  select * into me from public.profiles where id = auth.uid() and account_type = 'agency' and agency_id is null and approved;
  if not found then raise exception 'Only the agency owner can ask for a plan.'; end if;
  if not exists (select 1 from public.plans where code = p_plan and code <> 'pilot') then raise exception 'Unknown plan.'; end if;
  update public.plan_requests set handled = true where agency_id = me.id and not handled;
  insert into public.plan_requests (agency_id, plan) values (me.id, p_plan);
  for admin in select id from public.profiles where is_admin loop
    perform public.queue_alert(admin, 'Plan request', me.full_name || ' wants the ' || (select name from public.plans where code = p_plan) || ' plan.', 'plan:' || me.id);
  end loop;
end;
$$;

-- Wakes the emailer. A problem here must never stop a request.
create or replace function public.wake_plan_mail() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform net.http_post(url := 'https://uspkpccqkyuqxuzvdxcl.supabase.co/functions/v1/plan-mail', body := '{}'::jsonb);
  return null;
exception when others then
  return null;
end;
$$;
drop trigger if exists wake_plan_mail on public.plan_requests;
create trigger wake_plan_mail after insert on public.plan_requests
  for each statement execute function public.wake_plan_mail();

-- The emailer takes each waiting request once
create or replace function public.claim_plan_emails()
returns table (request uuid, agency uuid, agency_name text, agency_email text, plan_name text, price_pence int, fills int, state json, send_to text[])
language sql security definer set search_path = '' as $$
  with claimed as (
    update public.plan_requests set emailed_at = now()
    where emailed_at is null and not handled and created_at > now() - interval '7 days'
    returning id, agency_id, plan
  )
  select c.id, p.id, p.full_name, u.email::text, pl.name, pl.price_pence, pl.monthly_fills, public.agency_fill_state(p.id),
    array(select au.email::text from public.profiles ap join auth.users au on au.id = ap.id where ap.is_admin)
  from claimed c join public.profiles p on p.id = c.agency_id
    join auth.users u on u.id = p.id join public.plans pl on pl.code = c.plan;
$$;

-- Makes the next invoice. Refuses a second one for the same plan straight after the first.
create or replace function public.new_invoice(p_agency uuid, p_plan text) returns json
language plpgsql security definer set search_path = '' as $$
declare a public.profiles; pl public.plans; mail text; inv public.invoices;
begin
  select * into a from public.profiles where id = p_agency and account_type = 'agency' and agency_id is null for update;
  if not found then raise exception 'Agency not found.'; end if;
  select * into pl from public.plans where code = p_plan and price_pence > 0;
  if not found then raise exception 'Pick a paid plan first.'; end if;
  if exists (select 1 from public.invoices where agency_id = p_agency and plan = p_plan and created_at > now() - interval '10 minutes') then
    raise exception 'You just sent this invoice. Wait 10 minutes to send it again.'; end if;
  select email into mail from auth.users where id = p_agency;
  insert into public.invoices (agency_id, agency_name, agency_email, plan, amount_pence)
  values (p_agency, a.full_name, mail, p_plan, pl.price_pence) returning * into inv;
  return json_build_object('number', inv.number, 'agency_name', inv.agency_name, 'agency_email', inv.agency_email,
    'plan_name', pl.name, 'fills', pl.monthly_fills, 'amount_pence', inv.amount_pence, 'issued_on', inv.issued_on, 'due_on', inv.due_on);
end;
$$;

-- Admin only: one agency, opened from the email or the phone alert
create or replace function public.admin_agency(p_agency uuid) returns json
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Admins only.'; end if;
  return (select json_build_object('id', p.id, 'name', p.full_name, 'email', u.email, 'state', public.agency_fill_state(p.id),
      'requested', (select r.plan from public.plan_requests r where r.agency_id = p.id and not r.handled order by r.created_at desc limit 1),
      'plans', (select json_agg(json_build_object('code', code, 'name', name, 'price_pence', price_pence) order by sort) from public.plans),
      'invoice', (select json_build_object('number', i.number, 'plan', i.plan, 'due_on', i.due_on, 'sent_at', i.sent_at)
        from public.invoices i where i.agency_id = p.id and i.sent_at is not null order by i.number desc limit 1))
    from public.profiles p join auth.users u on u.id = p.id
    where p.id = p_agency and p.account_type = 'agency' and p.agency_id is null);
end;
$$;

revoke execute on function public.wake_plan_mail(), public.claim_plan_emails(), public.new_invoice(uuid, text), public.admin_agency(uuid)
  from public, anon, authenticated;
grant execute on function public.claim_plan_emails(), public.new_invoice(uuid, text) to service_role;
grant execute on function public.admin_agency(uuid) to authenticated;

commit;
