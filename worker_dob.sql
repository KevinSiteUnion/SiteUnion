-- SiteUnion: workers give their date of birth. Run once in Supabase: SQL Editor > New query > paste > Run.
-- Run fill_credits.sql first.
--
-- * Sign-up asks workers for a date of birth. You must be 18 or over.
-- * Agencies see a worker's AGE (never the birthday) once the worker has booked with them.
-- * The birthday is only shown if the worker chooses to show it for a Home Office share code check.
--   (If they upload a passport photo, it is of course visible in the photo.)
-- * Workers already signed up must add it before their next booking.

begin;

alter table public.profiles add column date_of_birth date;
alter table public.rtw_declarations add column share_dob boolean not null default false;

create function public.check_dob(d date) returns void
language plpgsql stable set search_path = '' as $$
begin
  if d is null then raise exception 'Please add your date of birth.'; end if;
  if d < date '1900-01-01' or d > public.uk_today() then raise exception 'Check your date of birth.'; end if;
  if d > (public.uk_today() - interval '18 years')::date then raise exception 'You must be 18 or over to use SiteUnion.'; end if;
end;
$$;

-- Workers must give it when they sign up. Agencies don't need one.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
declare kind text := case when new.raw_user_meta_data ->> 'account_type' = 'agency' then 'agency' else 'worker' end;
        dob date;
begin
  if kind = 'worker' then
    begin dob := (new.raw_user_meta_data ->> 'date_of_birth')::date; exception when others then dob := null; end;
    perform public.check_dob(dob);
  end if;
  insert into public.profiles (id, full_name, account_type, date_of_birth)
  values (
    new.id,
    left(coalesce(nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''), 'New user'), 100),
    kind, dob
  );
  return new;
end;
$$;

-- Workers already signed up (or anyone fixing a mistake) set it here
create function public.set_my_dob(p_dob date) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.profiles where id = auth.uid() and account_type = 'worker') then
    raise exception 'Only workers add a date of birth.'; end if;
  perform public.check_dob(p_dob);
  update public.profiles set date_of_birth = p_dob where id = auth.uid();
end;
$$;

-- The worker chooses whether agencies see their birthday for a share code check
create function public.set_share_dob(p_share boolean) returns void
language sql security definer set search_path = '' as $$
  update public.rtw_declarations set share_dob = coalesce(p_share, false) where worker_id = auth.uid();
$$;

-- Age of the people booked on an agency's shifts. The birthday only if the worker chose to show it.
create function public.booked_worker_ages() returns table (booking_id uuid, age int, dob date)
language sql stable security definer set search_path = '' as $$
  select b.id, extract(year from age(public.uk_today(), p.date_of_birth))::int,
         case when d.share_dob then p.date_of_birth end
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = public.my_agency()
  join public.profiles p on p.id = b.worker_id
  left join public.rtw_declarations d on d.worker_id = b.worker_id
  where b.status = 'booked' and p.date_of_birth is not null;
$$;

-- Booking needs a date of birth as well as the right to work photo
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
  if not exists (select 1 from public.rtw_declarations where worker_id = me and photo_path is not null) then
    raise exception 'Add your right to work photo in your Profile first.'; end if;
  if (select date_of_birth from public.profiles where id = me) is null then
    raise exception 'Add your date of birth in your Profile first.'; end if;

  select * into s from public.shifts where id = p_shift for update;
  if not found or s.end_date < public.uk_today() or s.visibility <> 'public' or s.cancelled_at is not null then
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

create or replace function public.accept_proposal(p_id uuid) returns void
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
  if not exists (select 1 from public.rtw_declarations where worker_id = me and photo_path is not null) then
    raise exception 'Add your right to work photo in your Profile first.'; end if;
  if (select date_of_birth from public.profiles where id = me) is null then
    raise exception 'Add your date of birth in your Profile first.'; end if;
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

revoke execute on function public.check_dob(date), public.set_my_dob(date), public.set_share_dob(boolean),
  public.booked_worker_ages(), public.join_shift(uuid), public.accept_proposal(uuid) from public, anon, authenticated;
grant execute on function public.set_my_dob(date), public.set_share_dob(boolean), public.booked_worker_ages(),
  public.join_shift(uuid), public.accept_proposal(uuid) to authenticated;

commit;
