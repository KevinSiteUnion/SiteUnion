-- SiteUnion: checking new agencies, and one private team code per agency.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Needs the earlier steps (including fill_credits.sql and worker_dob.sql) to have been run first.

begin;

---------------------------------------------------------------- Agency applications

-- A new agency gives company details. They are kept for you to check, and only you can see them.
alter table public.profiles
  add column contact_name text,
  add column company_number text,
  add column phone text,
  add column website text,
  add column about text,
  add column applied_at timestamptz,
  add column rejected_at timestamptz,
  add column reject_reason text,
  add column team_code text unique,
  add column team_open boolean not null default true;

create function public.new_team_code() returns text
language sql volatile set search_path = '' as $$
  select upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));
$$;

-- Sign-up. Workers give a date of birth. A new agency gives company details.
-- Someone joining an agency's team gives that agency's team code instead.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  meta jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  kind text := case when meta ->> 'account_type' = 'agency' then 'agency' else 'worker' end;
  person text := left(coalesce(nullif(trim(meta ->> 'full_name'), ''), 'New user'), 100);
  dob date;
  team text := regexp_replace(upper(coalesce(meta ->> 'team_code', '')), '[^A-Z0-9]', '', 'g');
  boss uuid;
  cname text := left(trim(coalesce(meta ->> 'company_name', '')), 100);
  cnum text := regexp_replace(upper(coalesce(meta ->> 'company_number', '')), '[^A-Z0-9]', '', 'g');
  ph text := left(trim(coalesce(meta ->> 'phone', '')), 30);
  site text := left(trim(coalesce(meta ->> 'website', '')), 200);
  about text := left(trim(coalesce(meta ->> 'about', '')), 500);
  sole boolean := coalesce(meta ->> 'sole_trader', '') = 'true';
begin
  if kind = 'worker' then
    begin dob := (meta ->> 'date_of_birth')::date; exception when others then dob := null; end;
    perform public.check_dob(dob);
    insert into public.profiles (id, full_name, account_type, date_of_birth)
    values (new.id, person, 'worker', dob);
  elsif team <> '' then
    select o.id into boss from public.profiles o
    where o.team_code = team and o.team_open and o.approved and o.agency_id is null and o.account_type = 'agency';
    if boss is null then raise exception 'That team code is wrong, or the agency has turned joining off.'; end if;
    if (select count(*) from public.profiles s where s.agency_id = boss) >= 10 then
      raise exception 'That team is full.'; end if;
    insert into public.profiles (id, full_name, account_type, agency_id) values (new.id, person, 'agency', boss);
    insert into public.activity (agency_id, actor_id, action) values (boss, new.id, 'joined the team');
    perform public.queue_alert(boss, 'New team member', person || ' joined your team.');
  else
    if length(cname) < 2 then raise exception 'Enter the agency name.'; end if;
    if length(regexp_replace(ph, '[^0-9]', '', 'g')) not between 10 and 15 then
      raise exception 'Enter a phone number.'; end if;
    if not sole and cnum !~ '^[A-Z0-9]{8}$' then raise exception 'Enter the 8 character Companies House number.'; end if;
    if sole and length(about) < 20 then raise exception 'Tell us a little about the business.'; end if;
    insert into public.profiles (id, full_name, contact_name, account_type, company_number, phone, website, about, applied_at)
    values (new.id, cname, person, 'agency', case when sole then null else cnum end, ph,
            nullif(site, ''), nullif(about, ''), now());
    perform public.queue_alert(p.id, 'New agency application', cname) from public.profiles p where p.is_admin;
  end if;
  return new;
end;
$$;

-- Only you: who is waiting to be let in
create function public.admin_applications() returns json
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Admins only.'; end if;
  return (select coalesce(json_agg(json_build_object('id', p.id, 'name', p.full_name, 'contact', p.contact_name,
      'email', u.email, 'phone', p.phone, 'website', p.website, 'number', p.company_number, 'about', p.about,
      'applied', coalesce(p.applied_at, u.created_at)) order by coalesce(p.applied_at, u.created_at)), '[]')
    from public.profiles p join auth.users u on u.id = p.id
    where p.account_type = 'agency' and p.agency_id is null and not p.approved
      and p.rejected_at is null and p.applied_at is not null);
end;
$$;

-- Only you: let an agency in, or turn it down with a reason it will see
create function public.admin_decide_agency(p_agency uuid, p_approve boolean, p_reason text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare reason text := left(trim(coalesce(p_reason, '')), 300);
begin
  if not public.is_admin() then raise exception 'Admins only.'; end if;
  if not p_approve and length(reason) < 3 then raise exception 'Give a short reason.'; end if;
  if p_approve then
    update public.profiles set approved = true, rejected_at = null, reject_reason = null
    where id = p_agency and account_type = 'agency' and agency_id is null and not approved;
  else
    update public.profiles set rejected_at = now(), reject_reason = reason
    where id = p_agency and account_type = 'agency' and agency_id is null and not approved and rejected_at is null;
  end if;
  if not found then raise exception 'That application has already been dealt with.'; end if;
  if p_approve then
    perform public.queue_alert(p_agency, 'You are approved', 'You can now post shifts and see workers.');
  else
    perform public.queue_alert(p_agency, 'Application not accepted', 'Open SiteUnion to see why.');
  end if;
end;
$$;

-- The agency's own screen: waiting, or turned down (with the reason)
create or replace function public.my_agency_info() returns json
language sql stable security definer set search_path = '' as $$
  select json_build_object('name', o.full_name, 'owner', me.agency_id is null, 'approved', o.approved,
                           'rejected', o.rejected_at is not null, 'reason', o.reject_reason)
  from public.profiles me
  join public.profiles o on o.id = coalesce(me.agency_id, me.id)
  where me.id = auth.uid() and me.account_type = 'agency';
$$;

---------------------------------------------------------------- One private team code per agency

-- The one-time 7 day codes are replaced
drop function if exists public.create_staff_code();
drop table if exists public.staff_codes;

-- The owner's code (made the first time they look), whether joining is open, and how many are in
create function public.my_team_code() returns json
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); c text; o boolean;
begin
  select team_code, team_open into c, o from public.profiles
  where id = me and account_type = 'agency' and approved and agency_id is null for update;
  if not found then raise exception 'Only the agency owner has a team code.'; end if;
  if c is null then
    loop
      c := public.new_team_code();
      begin update public.profiles set team_code = c where id = me; exit;
      exception when unique_violation then null; end;
    end loop;
  end if;
  return json_build_object('code', c, 'open', o, 'people', (select count(*) from public.profiles where agency_id = me), 'max', 10);
end;
$$;

-- A new code. The old one and any links with it stop working. People already in stay in.
create function public.reset_team_code() returns text
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); c text;
begin
  perform 1 from public.profiles where id = me and account_type = 'agency' and approved and agency_id is null for update;
  if not found then raise exception 'Only the agency owner has a team code.'; end if;
  loop
    c := public.new_team_code();
    begin update public.profiles set team_code = c where id = me; exit;
    exception when unique_violation then null; end;
  end loop;
  insert into public.activity (agency_id, actor_id, action) values (me, me, 'made a new team code');
  return c;
end;
$$;

create function public.set_team_open(p_open boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.profiles set team_open = coalesce(p_open, true)
  where id = auth.uid() and account_type = 'agency' and approved and agency_id is null;
  if not found then raise exception 'Only the agency owner can change this.'; end if;
end;
$$;

-- Used on the invite page, before anyone has an account: which agency is this code for?
-- Gives only the agency name, and nothing at all for a wrong, closed or full code.
create function public.team_code_agency(p_code text) returns text
language sql stable security definer set search_path = '' as $$
  select o.full_name from public.profiles o
  where length(regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g')) = 12
    and o.team_code = regexp_replace(upper(p_code), '[^A-Z0-9]', '', 'g')
    and o.team_open and o.approved and o.agency_id is null and o.account_type = 'agency'
    and (select count(*) from public.profiles s where s.agency_id = o.id) < 10;
$$;

-- For someone who already has a new agency account and then gets a code
create or replace function public.join_team(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  boss uuid;
  who text;
begin
  select full_name into who from public.profiles
  where id = me and account_type = 'agency' and not approved and agency_id is null for update;
  if not found then raise exception 'Only a new agency account can join a team.'; end if;
  select o.id into boss from public.profiles o
  where o.team_code = regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g')
    and o.team_open and o.approved and o.agency_id is null and o.account_type = 'agency';
  if boss is null then raise exception 'That code is wrong, or the agency has turned joining off.'; end if;
  if (select count(*) from public.profiles s where s.agency_id = boss) >= 10 then
    raise exception 'That team is full.'; end if;
  update public.profiles set agency_id = boss, applied_at = null where id = me;
  insert into public.activity (agency_id, actor_id, action) values (boss, me, 'joined the team');
  perform public.queue_alert(boss, 'New team member', who || ' joined your team.');
end;
$$;

-- The team list shows the owner's own name, and when each person joined
drop function public.team();
create function public.team()
returns table (id uuid, full_name text, email text, is_owner boolean, joined timestamptz)
language sql stable security definer set search_path = '' as $$
  select p.id, case when p.agency_id is null then coalesce(p.contact_name, p.full_name) else p.full_name end,
         u.email::text, p.agency_id is null, u.created_at
  from public.profiles p join auth.users u on u.id = p.id
  where p.account_type = 'agency' and coalesce(p.agency_id, p.id) = public.my_agency()
  order by p.agency_id is not null, u.created_at;
$$;

revoke execute on function public.new_team_code(), public.admin_applications(),
  public.admin_decide_agency(uuid, boolean, text), public.my_agency_info(), public.my_team_code(),
  public.reset_team_code(), public.set_team_open(boolean), public.team_code_agency(text),
  public.join_team(text), public.team() from public, anon, authenticated;
grant execute on function public.admin_applications(), public.admin_decide_agency(uuid, boolean, text),
  public.my_agency_info(), public.my_team_code(), public.reset_team_code(), public.set_team_open(boolean),
  public.join_team(text), public.team() to authenticated;
grant execute on function public.team_code_agency(text) to anon, authenticated;

commit;
