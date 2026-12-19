-- SiteUnion: Work history and Share my profile.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
--
-- Work history only uses facts the Reliability Score already counts:
-- completed shifts, how many agencies, and which roles. No ratings, no comments,
-- and never the names of other agencies.

-- The facts, for one worker. Not callable from the app on its own.
create or replace function public.work_history(p_worker uuid) returns json
language sql stable security definer set search_path = '' as $$
  select json_build_object(
    'completed', (select count(*) from public.attendance_records a
                  where a.worker_id = p_worker and a.kind = 'completed'),
    'agencies', (select count(distinct s.agency_id) from public.attendance_records a
                 join public.bookings b on b.id = a.booking_id
                 join public.shifts s on s.id = b.shift_id
                 where a.worker_id = p_worker and a.kind = 'completed'),
    'roles', coalesce((select json_agg(json_build_array(x.role, x.n) order by x.n desc, x.role)
                       from (select s.role, count(*) as n from public.attendance_records a
                             join public.bookings b on b.id = a.booking_id
                             join public.shifts s on s.id = b.shift_id
                             where a.worker_id = p_worker and a.kind = 'completed'
                             group by s.role) x), '[]'::json));
$$;

-- For an agency looking at a worker who is booked with them, or who they saved
create or replace function public.agency_work_history(p_worker uuid) returns json
language plpgsql stable security definer set search_path = '' as $$
declare agency uuid := public.my_agency();
begin
  if agency is null or not (public.agency_knows(agency, p_worker)
     or exists (select 1 from public.saved_workers w where w.agency_id = agency and w.worker_id = p_worker)) then
    raise exception 'Profile not available.';
  end if;
  return public.work_history(p_worker);
end;
$$;

-- A worker's share link. Turning it off deletes it, so old links stop working.
create table if not exists public.profile_links (
  worker_id uuid primary key references public.profiles (id) on delete cascade,
  code text not null unique,
  created_at timestamptz not null default now()
);
alter table public.profile_links enable row level security;
revoke all on public.profile_links from anon, authenticated;

-- The worker's current link code, or null when it's off
create or replace function public.my_profile_link() returns text
language sql stable security definer set search_path = '' as $$
  select code from public.profile_links where worker_id = auth.uid();
$$;

-- Make the link. Only for workers who have added their details and have a checked card.
create or replace function public.make_profile_link() returns text
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); c text;
begin
  if not exists (select 1 from public.profiles p where p.id = me and p.account_type = 'worker') then
    raise exception 'Only workers can share a profile.';
  end if;
  if not exists (select 1 from public.worker_profiles w where w.id = me)
     or not exists (select 1 from public.documents d where d.worker_id = me and d.status = 'verified') then
    raise exception 'Finish setting up your profile first.';
  end if;
  select code into c from public.profile_links where worker_id = me;
  if c is null then
    c := substr(replace(gen_random_uuid()::text, '-', ''), 1, 12);
    insert into public.profile_links (worker_id, code) values (me, c);
  end if;
  return c;
end;
$$;

create or replace function public.stop_profile_link() returns void
language sql security definer set search_path = '' as $$
  delete from public.profile_links where worker_id = auth.uid();
$$;

-- What anyone with the link sees. First name and surname initial only.
-- Never: postcode, email, age, date of birth, phone or documents.
create or replace function public.shared_profile(p_code text) returns json
language plpgsql stable security definer set search_path = '' as $$
declare who uuid; words text[]; nm text; rel record;
begin
  select worker_id into who from public.profile_links where code = lower(trim(coalesce(p_code, '')));
  if who is null then return null; end if;
  select regexp_split_to_array(trim(full_name), '\s+') into words from public.profiles where id = who;
  nm := coalesce(words[1], '');
  if array_length(words, 1) > 1 then nm := nm || ' ' || upper(left(words[array_length(words, 1)], 1)) || '.'; end if;
  select * into rel from public.reliability(who);
  return json_build_object(
    'name', nm,
    'roles', (select job_roles from public.worker_profiles where id = who),
    'since', (select created_at from public.profiles where id = who),
    'score', rel.score, 'no_shows', rel.no_shows, 'late_cancels', rel.late_cancels,
    'history', public.work_history(who),
    'cards', coalesce((select json_agg(json_build_object('kind', d.kind, 'expires_on', d.expires_on) order by d.kind)
                       from public.documents d where d.worker_id = who and d.status = 'verified'
                       and (d.expires_on is null or d.expires_on >= public.uk_today())), '[]'::json));
end;
$$;

revoke execute on function public.work_history(uuid), public.agency_work_history(uuid),
  public.my_profile_link(), public.make_profile_link(), public.stop_profile_link(),
  public.shared_profile(text) from public, anon, authenticated;
grant execute on function public.agency_work_history(uuid), public.my_profile_link(),
  public.make_profile_link(), public.stop_profile_link() to authenticated;
grant execute on function public.shared_profile(text) to anon, authenticated;
