-- SiteUnion database setup, step 2: accounts.
-- Run once in Supabase: SQL Editor > New query > paste > Run.

-- One profile for each login
create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  full_name text not null,
  account_type text not null check (account_type in ('worker', 'agency')),
  approved boolean not null default false,  -- only you will approve agencies
  created_at timestamptz not null default now()
);

-- Row level security: a signed-in person can read their own profile and nothing else
alter table public.profiles enable row level security;
revoke all on public.profiles from anon, authenticated;
grant select on public.profiles to authenticated;
create policy "Read own profile" on public.profiles
  for select to authenticated using ((select auth.uid()) = id);

-- Creates the profile automatically when someone signs up
create function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, full_name, account_type)
  values (
    new.id,
    left(coalesce(nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''), 'New user'), 100),
    case when new.raw_user_meta_data ->> 'account_type' = 'agency' then 'agency' else 'worker' end
  );
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();
