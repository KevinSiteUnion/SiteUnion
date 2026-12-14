-- SiteUnion database setup, step 3: worker profiles.
-- Run once in Supabase: SQL Editor > New query > paste > Run.

create table public.worker_profiles (
  id uuid primary key references public.profiles (id) on delete cascade,
  postcode_area text not null check (char_length(postcode_area) between 2 and 4),
  travel_miles int not null check (travel_miles between 1 and 200),
  job_roles text[] not null check (
    cardinality(job_roles) > 0 and job_roles <@ array['Labourer','Banksman','Traffic marshal',
    'Skilled trade','Plant operator','Supervisor','Site manager']
  ),
  min_rate numeric(5,2) check (min_rate between 0 and 200)
);

-- Workers can see and change only their own profile
alter table public.worker_profiles enable row level security;
revoke all on public.worker_profiles from anon, authenticated;
grant select, insert, update on public.worker_profiles to authenticated;

create policy "Read own worker profile" on public.worker_profiles
  for select to authenticated using ((select auth.uid()) = id);

create policy "Create own worker profile" on public.worker_profiles
  for insert to authenticated with check (
    (select auth.uid()) = id
    and exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.account_type = 'worker')
  );

create policy "Change own worker profile" on public.worker_profiles
  for update to authenticated using ((select auth.uid()) = id) with check ((select auth.uid()) = id);
