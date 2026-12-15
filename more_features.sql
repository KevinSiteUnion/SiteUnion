-- SiteUnion database setup, step 9: card matching, availability, staff logins, account deletion.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Needs attendance.sql, documents.sql and right_to_work.sql to have been run first.

begin;

---------------------------------------------------------------- Staff logins

-- Empty for workers and agency owners. For staff, the owner they work for.
alter table public.profiles add column agency_id uuid references public.profiles (id) on delete set null;

-- The agency the signed-in person acts for: owner or staff, and only while the agency is approved
create function public.my_agency() returns uuid
language sql stable security definer set search_path = '' as $$
  select o.id from public.profiles me
  join public.profiles o on o.id = coalesce(me.agency_id, me.id)
  where me.id = auth.uid() and me.account_type = 'agency'
    and o.account_type = 'agency' and o.approved;
$$;

create function public.my_agency_info() returns json
language sql stable security definer set search_path = '' as $$
  select json_build_object('name', o.full_name, 'owner', me.agency_id is null, 'approved', o.approved)
  from public.profiles me
  join public.profiles o on o.id = coalesce(me.agency_id, me.id)
  where me.id = auth.uid() and me.account_type = 'agency';
$$;

-- Who did what. Names are looked up when read, so deleted accounts disappear from it.
create table public.activity (
  id bigint generated always as identity primary key,
  agency_id uuid not null references public.profiles (id) on delete cascade,
  actor_id uuid references public.profiles (id) on delete set null,
  worker_id uuid references public.profiles (id) on delete set null,
  action text not null,
  created_at timestamptz not null default now()
);
alter table public.activity enable row level security;
revoke all on public.activity from anon, authenticated;

create function public.log_activity(p_action text, p_worker uuid default null) returns void
language sql security definer set search_path = '' as $$
  insert into public.activity (agency_id, actor_id, worker_id, action)
  select p.id, auth.uid(), p_worker, p_action from public.profiles p where p.id = public.my_agency();
$$;

create function public.team_activity()
returns table (actor text, worker text, action text, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select coalesce(a.full_name, 'Deleted account'),
         case when x.worker_id is not null then w.full_name end, x.action, x.created_at
  from public.activity x
  left join public.profiles a on a.id = x.actor_id
  left join public.profiles w on w.id = x.worker_id
  where x.agency_id = public.my_agency()
  order by x.id desc limit 30;
$$;

-- One-time codes an owner gives to a colleague
create table public.staff_codes (
  code text primary key,
  agency_id uuid not null references public.profiles (id) on delete cascade,
  expires_at timestamptz not null default now() + interval '7 days',
  used_by uuid references public.profiles (id) on delete set null,
  used_at timestamptz
);
alter table public.staff_codes enable row level security;
revoke all on public.staff_codes from anon, authenticated;

create function public.create_staff_code() returns text
language plpgsql security definer set search_path = '' as $$
declare new_code text := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
begin
  if not exists (select 1 from public.profiles
                 where id = auth.uid() and account_type = 'agency' and approved and agency_id is null) then
    raise exception 'Only the agency owner can add staff.'; end if;
  if (select count(*) from public.staff_codes
      where agency_id = auth.uid() and used_at is null and expires_at > now()) >= 10 then
    raise exception 'You have 10 unused codes already. Wait for some to run out.'; end if;
  insert into public.staff_codes (code, agency_id) values (new_code, auth.uid());
  return new_code;
end;
$$;

create function public.join_team(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  boss uuid;
begin
  perform 1 from public.profiles
  where id = me and account_type = 'agency' and not approved and agency_id is null for update;
  if not found then raise exception 'Only a new agency account can join a team.'; end if;
  update public.staff_codes c set used_by = me, used_at = now()
  from public.profiles o
  where c.code = upper(trim(p_code)) and c.used_at is null and c.expires_at > now()
    and o.id = c.agency_id and o.approved
  returning c.agency_id into boss;
  if boss is null then raise exception 'That code is wrong, used or out of date.'; end if;
  update public.profiles set agency_id = boss where id = me;
  perform public.log_activity('joined the team');
end;
$$;

create function public.team()
returns table (id uuid, full_name text, email text, is_owner boolean)
language sql stable security definer set search_path = '' as $$
  select p.id, p.full_name, u.email::text, p.agency_id is null
  from public.profiles p join auth.users u on u.id = p.id
  where p.account_type = 'agency' and coalesce(p.agency_id, p.id) = public.my_agency()
  order by p.agency_id is not null, p.full_name;
$$;

create function public.remove_staff(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare gone text;
begin
  update public.profiles set agency_id = null
  where id = p_id and agency_id = auth.uid() returning full_name into gone;
  if gone is null then raise exception 'That person is not on your team.'; end if;
  perform public.log_activity('removed ' || gone || ' from the team');
end;
$$;

-- Everything an agency could do, its staff can now do too
alter table public.shifts alter column agency_id set default public.my_agency();

drop policy "Approved agency posts" on public.shifts;
create policy "Approved agency posts" on public.shifts for insert to authenticated
  with check (agency_id = (select public.my_agency()));
drop policy "Agency deletes own" on public.shifts;
create policy "Agency deletes own" on public.shifts for delete to authenticated
  using (agency_id = (select public.my_agency()));

drop policy "Read own checks" on public.rtw_checks;
create policy "Read own checks" on public.rtw_checks for select to authenticated
  using (worker_id = (select auth.uid()) or agency_id = (select public.my_agency()));

create function public.log_shift() returns trigger
language plpgsql security definer set search_path = '' as $$
declare s public.shifts;
begin
  if tg_op = 'INSERT' then s := new; else s := old; end if;
  if s.agency_id = public.my_agency() then
    perform public.log_activity(
      case when tg_op = 'INSERT' then 'published' else 'deleted' end
      || ' a shift: ' || s.role || ', ' || s.location);
  end if;
  return null;
end;
$$;
create trigger log_shift after insert or delete on public.shifts
  for each row execute function public.log_shift();

---------------------------------------------------------------- Card matching

-- The cards SiteUnion can verify. A shift asking for one of these makes it required.
-- Anything else an agency types is shown to workers but not enforced.
create table public.card_kinds (name text primary key);
alter table public.card_kinds enable row level security;
revoke all on public.card_kinds from anon, authenticated;
insert into public.card_kinds (name) values
  ('Green CSCS card (Labourer)'), ('Blue CSCS card (Skilled Worker)'),
  ('Gold CSCS card (Supervisor or Advanced Craft)'), ('Black CSCS card (Manager)'),
  ('Red CSCS card (Trainee or Experienced)'), ('White CSCS card (Professionally Qualified)'),
  ('Manual Handling'), ('Health and Safety Awareness'), ('Asbestos Awareness'), ('Working at Height'),
  ('First Aid at Work'), ('Emergency First Aid'), ('Fire Marshal'), ('Traffic Marshal / Banksman'),
  ('CPCS Slinger and Signaller'), ('CPCS plant card'), ('NPORS plant card'), ('PASMA (scaffold towers)'),
  ('IPAF (powered access)'), ('SSSTS (site supervisor)'), ('SMSTS (site manager)'), ('NVQ Level 2'),
  ('NVQ Level 3'), ('ECS card (electrical)'), ('Confined Spaces'), ('Abrasive Wheels'), ('Face Fit Test');

-- The required cards the signed-in worker does not hold, verified and in date on the start day
create function public.missing_cards(p_requirements text, p_start date) returns text[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(k.name order by k.name), '{}')
  from public.card_kinds k
  where lower(k.name) in (select lower(trim(r)) from unnest(string_to_array(p_requirements, ',')) r)
    and not exists (select 1 from public.documents d
      where d.worker_id = auth.uid() and d.status = 'verified' and lower(d.kind) = lower(k.name)
        and (d.expires_on is null or d.expires_on >= greatest(p_start, public.uk_today())));
$$;

-- Workers only see shifts they qualify for, plus any they already have a booking on
drop policy "Read shifts" on public.shifts;
create policy "Read shifts" on public.shifts for select to authenticated using (
  agency_id = (select public.my_agency())
  or (
    exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.account_type = 'worker')
    and (cardinality(public.missing_cards(requirements, start_date)) = 0
      or exists (select 1 from public.bookings b where b.shift_id = shifts.id and b.worker_id = (select auth.uid())))
  )
);

-- So a worker knows why the list is short, without seeing the shifts themselves
create function public.hidden_shifts() returns json
language sql stable security definer set search_path = '' as $$
  with hidden as (
    select s.id, public.missing_cards(s.requirements, s.start_date) as missing
    from public.shifts s
    where s.end_date >= public.uk_today() and s.booked < s.places
      and exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'worker')
      and not exists (select 1 from public.bookings b where b.shift_id = s.id and b.worker_id = auth.uid())
  )
  select json_build_object(
    'count', (select count(*) from hidden where cardinality(missing) > 0),
    'missing', (select coalesce(json_agg(distinct m), '[]') from hidden, unnest(missing) m));
$$;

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
  if not found or s.end_date < public.uk_today() then raise exception 'This shift is no longer available.'; end if;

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

-- A CSCS card can't be verified without its expiry date
create or replace function public.review_document(p_id uuid, p_ok boolean, p_note text default null,
  p_expires date default null) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Only SiteUnion can check documents.'; end if;
  if not p_ok and char_length(trim(coalesce(p_note, ''))) = 0 then
    raise exception 'Please give a reason.'; end if;
  if p_ok and p_expires < public.uk_today() then
    raise exception 'That date has passed, so it can''t be verified.'; end if;
  if p_ok and p_expires is null
     and exists (select 1 from public.documents where id = p_id and kind ilike '%CSCS%') then
    raise exception 'Enter the expiry date on the card.'; end if;
  update public.documents set
    status = case when p_ok then 'verified' else 'rejected' end,
    note = case when p_ok then null else left(trim(p_note), 300) end,
    expires_on = case when p_ok then p_expires else expires_on end,
    reviewed_at = now(), reviewed_by = auth.uid()
  where id = p_id;
  if not found then raise exception 'Document not found.'; end if;
end;
$$;

---------------------------------------------------------------- Agency actions, now for staff too

create or replace function public.reject_booking(p_booking uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare worker uuid;
begin
  if char_length(trim(coalesce(p_reason, ''))) = 0 then raise exception 'Please give a reason.'; end if;
  update public.bookings b set status = 'rejected', reason = left(trim(p_reason), 500), changed_at = now()
  from public.shifts s
  where b.id = p_booking and b.shift_id = s.id and s.agency_id = public.my_agency()
    and b.status = 'booked' and b.attendance is null
  returning b.worker_id into worker;
  if not found then raise exception 'Booking not found.'; end if;
  perform public.log_activity('rejected a booking', worker);
end;
$$;

create or replace function public.mark_attendance(p_booking uuid, p_result text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  b public.bookings;
  s public.shifts;
begin
  select bk.* into b from public.bookings bk join public.shifts sh on sh.id = bk.shift_id
  where bk.id = p_booking and sh.agency_id = public.my_agency() and bk.status = 'booked' for update of bk;
  if not found then raise exception 'Booking not found.'; end if;
  select * into s from public.shifts where id = b.shift_id;
  if p_result = 'completed' and public.uk_today() < s.end_date then
    raise exception 'You can mark this completed from the last day of the shift.'; end if;
  if p_result = 'no_show' and public.uk_today() < s.start_date then
    raise exception 'This shift hasn''t started yet.'; end if;

  delete from public.attendance_records where booking_id = p_booking and kind in ('completed', 'no_show');
  update public.bookings set attendance = p_result, changed_at = now() where id = p_booking;
  if p_result is not null then
    insert into public.attendance_records (booking_id, worker_id, kind) values (p_booking, b.worker_id, p_result);
  end if;
  perform public.log_activity(case p_result when 'completed' then 'marked a shift completed'
    when 'no_show' then 'marked a no-show' else 'removed an attendance mark' end, b.worker_id);
end;
$$;

create or replace function public.review_record(p_record uuid, p_action text) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.attendance_records;
begin
  select rec.* into r from public.attendance_records rec
  join public.bookings b on b.id = rec.booking_id
  join public.shifts s on s.id = b.shift_id
  where rec.id = p_record and s.agency_id = public.my_agency() for update of rec;
  if not found then raise exception 'Record not found.'; end if;

  if p_action in ('approve', 'decline') and r.emergency is not null then
    update public.attendance_records
    set emergency = case p_action when 'approve' then 'approved' else 'declined' end where id = p_record;
  elsif p_action = 'remove' and r.dispute is not null then
    delete from public.attendance_records where id = p_record;
    if r.kind = 'no_show' then update public.bookings set attendance = null where id = r.booking_id; end if;
  else
    raise exception 'That can''t be done for this record.';
  end if;
  perform public.log_activity(case p_action when 'approve' then 'approved an emergency'
    when 'decline' then 'declined an emergency' else 'removed a disputed record' end, r.worker_id);
end;
$$;

create or replace function public.agency_bookings()
returns table (id uuid, shift_id uuid, status text, reason text, full_name text,
               email text, postcode_area text, job_roles text[],
               attendance text, score json, history json, records json)
language sql security definer set search_path = '' as $$
  select b.id, b.shift_id, b.status, b.reason, p.full_name,
    case when b.status = 'booked' then u.email::text end,
    case when b.status = 'booked' then w.postcode_area end,
    case when b.status = 'booked' then w.job_roles end,
    b.attendance,
    case when b.status = 'booked' then (select to_json(r) from public.reliability(b.worker_id) r) end,
    -- Dates and outcomes only, so one agency can't see another agency's details
    case when b.status = 'booked' then (
      select json_agg(h) from (
        select (created_at at time zone 'Europe/London')::date as day, kind, emergency
        from public.attendance_records where worker_id = b.worker_id
        order by created_at desc limit 10) h) end,
    (select json_agg(x order by x.created_at) from public.attendance_records x where x.booking_id = b.id)
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = public.my_agency()
  join public.profiles p on p.id = b.worker_id
  join auth.users u on u.id = b.worker_id
  left join public.worker_profiles w on w.id = b.worker_id
  order by b.booked_at;
$$;

create or replace function public.booking_cards()
returns table (booking_id uuid, kind text, expires_on date)
language sql stable security definer set search_path = '' as $$
  select b.id, d.kind, d.expires_on
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = public.my_agency()
  join public.documents d on d.worker_id = b.worker_id and d.status = 'verified'
    and (d.expires_on is null or d.expires_on >= public.uk_today())
  where b.status = 'booked'
  order by d.kind;
$$;

create or replace function public.mark_right_to_work(p_booking uuid, p_method text, p_recheck date default null) returns void
language plpgsql security definer set search_path = '' as $$
declare worker uuid;
begin
  select b.worker_id into worker from public.bookings b
  join public.shifts s on s.id = b.shift_id
  where b.id = p_booking and s.agency_id = public.my_agency() and b.status = 'booked';
  if not found then raise exception 'Booking not found.'; end if;
  if p_recheck <= public.uk_today() then raise exception 'The check-again date must be in the future.'; end if;
  insert into public.rtw_checks (agency_id, worker_id, method, checked_on, recheck_on)
  values (public.my_agency(), worker, p_method, public.uk_today(), p_recheck)
  on conflict (agency_id, worker_id)
  do update set method = excluded.method, checked_on = excluded.checked_on, recheck_on = excluded.recheck_on;
  perform public.log_activity('recorded a right to work check', worker);
end;
$$;

create or replace function public.remove_right_to_work(p_booking uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare worker uuid;
begin
  delete from public.rtw_checks c using public.bookings b, public.shifts s
  where b.id = p_booking and s.id = b.shift_id and s.agency_id = public.my_agency()
    and c.agency_id = public.my_agency() and c.worker_id = b.worker_id
  returning c.worker_id into worker;
  if not found then raise exception 'No check to remove.'; end if;
  perform public.log_activity('removed a right to work check', worker);
end;
$$;

create or replace function public.booking_right_to_work()
returns table (booking_id uuid, proof text, method text, checked_on date, recheck_on date)
language sql stable security definer set search_path = '' as $$
  select b.id, d.proof, c.method, c.checked_on, c.recheck_on
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = public.my_agency()
  left join public.rtw_declarations d on d.worker_id = b.worker_id
  left join public.rtw_checks c on c.worker_id = b.worker_id and c.agency_id = public.my_agency()
  where b.status = 'booked';
$$;

---------------------------------------------------------------- Availability

-- Days a worker says they can't work
create table public.unavailability (
  id uuid primary key default gen_random_uuid(),
  worker_id uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  from_date date not null,
  to_date date not null,
  check (to_date >= from_date and to_date - from_date <= 366)
);
alter table public.unavailability enable row level security;
revoke all on public.unavailability from anon, authenticated;
grant select, delete on public.unavailability to authenticated;
grant insert (from_date, to_date) on public.unavailability to authenticated;
create policy "Read own days off" on public.unavailability
  for select to authenticated using (worker_id = (select auth.uid()));
create policy "Add own days off" on public.unavailability
  for insert to authenticated with check (
    worker_id = (select auth.uid())
    and exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.account_type = 'worker'));
create policy "Remove own days off" on public.unavailability
  for delete to authenticated using (worker_id = (select auth.uid()));

-- Agencies see only the days that clash with their own shift
create function public.booking_unavailability()
returns table (booking_id uuid, from_date date, to_date date)
language sql stable security definer set search_path = '' as $$
  select b.id, u.from_date, u.to_date
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = public.my_agency()
  join public.unavailability u on u.worker_id = b.worker_id
    and u.from_date <= s.end_date and u.to_date >= s.start_date
  where b.status = 'booked'
  order by u.from_date;
$$;

---------------------------------------------------------------- Deleting your account

-- Says why an account can't be deleted yet. Empty means it can.
create function public.delete_blocker() returns text
language sql stable security definer set search_path = '' as $$
  select case
    when p.is_admin then 'This account checks the cards, so it can''t be deleted here.'
    when p.account_type = 'worker' and exists (
      select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
      where b.worker_id = p.id and b.status = 'booked' and b.attendance is null
        and s.end_date >= public.uk_today())
      then 'Cancel your upcoming shifts first, so the agency knows.'
    when p.account_type = 'agency' and exists (
      select 1 from public.bookings b join public.shifts s on s.id = b.shift_id where s.agency_id = p.id)
      then 'Your agency has booking records that workers rely on. Contact SiteUnion to close it.'
  end
  from public.profiles p where p.id = auth.uid();
$$;

create function public.delete_account() returns void
language plpgsql security definer set search_path = '' as $$
declare why text := public.delete_blocker();
begin
  if auth.uid() is null then raise exception 'Log in first.'; end if;
  if why is not null then raise exception '%', why; end if;
  if exists (select 1 from storage.objects
             where bucket_id = 'documents' and (storage.foldername(name))[1] = auth.uid()::text) then
    raise exception 'Your uploaded files have to be removed first.'; end if;
  delete from auth.users where id = auth.uid();
end;
$$;

---------------------------------------------------------------- Who can call what

revoke execute on function public.my_agency(), public.my_agency_info(), public.log_activity(text, uuid),
  public.team_activity(), public.create_staff_code(), public.join_team(text), public.team(),
  public.remove_staff(uuid), public.missing_cards(text, date), public.hidden_shifts(),
  public.booking_unavailability(), public.delete_blocker(), public.delete_account()
  from public, anon, authenticated;
grant execute on function public.my_agency(), public.my_agency_info(), public.team_activity(),
  public.create_staff_code(), public.join_team(text), public.team(), public.remove_staff(uuid),
  public.missing_cards(text, date), public.hidden_shifts(), public.booking_unavailability(),
  public.delete_blocker(), public.delete_account() to authenticated;

commit;
