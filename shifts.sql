-- SiteUnion database setup, step 4: shifts.
-- Run once in Supabase: SQL Editor > New query > paste > Run.

create table public.shifts (
  id uuid primary key default gen_random_uuid(),
  agency_id uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  agency_name text not null default '',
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
  places int not null check (places between 1 and 500),
  requirements text not null check (char_length(requirements) between 1 and 500),
  duties text not null check (char_length(duties) between 1 and 1000),
  safety_risks text not null check (char_length(safety_risks) between 1 and 1000),
  expenses text not null check (char_length(expenses) between 1 and 500),
  created_at timestamptz not null default now(),
  check (end_date >= start_date)
);

-- The agency name is filled in by the database, so nobody can pretend to be another agency
create function public.set_agency_name() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  select full_name into new.agency_name from public.profiles where id = new.agency_id;
  return new;
end;
$$;
create trigger set_agency_name before insert on public.shifts
  for each row execute function public.set_agency_name();

alter table public.shifts enable row level security;
revoke all on public.shifts from anon, authenticated;
grant select, insert, delete on public.shifts to authenticated;

-- Agencies see their own shifts. Workers see all shifts.
create policy "Read shifts" on public.shifts for select to authenticated using (
  agency_id = (select auth.uid())
  or exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.account_type = 'worker')
);

-- Only an approved agency can post, and only as itself
create policy "Approved agency posts" on public.shifts for insert to authenticated with check (
  agency_id = (select auth.uid())
  and exists (select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.account_type = 'agency' and p.approved)
);

create policy "Agency deletes own" on public.shifts for delete to authenticated
  using (agency_id = (select auth.uid()));
