-- SiteUnion: removes the 10 person limit on agency teams.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Only needed if you already ran agency_checks.sql before this change.

begin;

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

create or replace function public.my_team_code() returns json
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
  return json_build_object('code', c, 'open', o, 'people', (select count(*) from public.profiles where agency_id = me));
end;
$$;

create or replace function public.team_code_agency(p_code text) returns text
language sql stable security definer set search_path = '' as $$
  select o.full_name from public.profiles o
  where length(regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g')) = 12
    and o.team_code = regexp_replace(upper(p_code), '[^A-Z0-9]', '', 'g')
    and o.team_open and o.approved and o.agency_id is null and o.account_type = 'agency';
$$;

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
  update public.profiles set agency_id = boss, applied_at = null where id = me;
  insert into public.activity (agency_id, actor_id, action) values (boss, me, 'joined the team');
  perform public.queue_alert(boss, 'New team member', who || ' joined your team.');
end;
$$;

commit;
