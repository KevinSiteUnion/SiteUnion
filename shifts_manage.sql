-- SiteUnion database setup: agencies can delete shifts, and a right to work photo is needed to book.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Needs rtw_photos.sql (and everything before it) to have been run first.
--
-- Deleting a shift:
--   * no bookings ever: the shift is simply removed
--   * workers booked: the shift is marked cancelled, each booked worker is told and their place is
--     released. This never lowers a worker's score (an agency cancellation never counts).
--   * attendance has been recorded: the shift is kept, because those records belong to the workers.

begin;

alter table public.shifts add column cancelled_at timestamptz;

-- Workers don't see cancelled shifts, unless they were booked on it
drop policy "Read shifts" on public.shifts;
create policy "Read shifts" on public.shifts for select to authenticated using (
  agency_id = (select public.my_agency())
  or (
    exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.account_type = 'worker')
    and (
      (visibility = 'public' and cancelled_at is null and cardinality(public.missing_cards(requirements, start_date)) = 0)
      or exists (select 1 from public.bookings b where b.shift_id = shifts.id and b.worker_id = (select auth.uid()))
    )
  )
);

create function public.delete_shift(p_shift uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare
  a uuid := public.my_agency();
  s public.shifts;
  told int;
begin
  select * into s from public.shifts where id = p_shift and agency_id = a for update;
  if not found then raise exception 'Shift not found.'; end if;
  if s.cancelled_at is not null then raise exception 'This shift is already deleted.'; end if;
  if exists (select 1 from public.bookings b where b.shift_id = p_shift and b.attendance is not null)
     or exists (select 1 from public.attendance_records r join public.bookings b on b.id = r.booking_id
                where b.shift_id = p_shift) then
    raise exception 'This shift has attendance records, so it has to be kept.'; end if;
  if not exists (select 1 from public.bookings where shift_id = p_shift) then
    delete from public.shifts where id = p_shift;
    perform public.log_activity('deleted the shift ' || s.role || ' in ' || s.location);
    return 0;
  end if;
  update public.bookings set status = 'rejected', reason = 'The agency cancelled this shift.', changed_at = now()
  where shift_id = p_shift and status = 'booked';
  get diagnostics told = row_count;
  update public.shifts set cancelled_at = now() where id = p_shift;
  perform public.log_activity('deleted the shift ' || s.role || ' in ' || s.location);
  return told;
end;
$$;

-- Cancelled shifts don't count as hidden shifts
create or replace function public.hidden_shifts() returns json
language sql stable security definer set search_path = '' as $$
  with hidden as (
    select s.id, public.missing_cards(s.requirements, s.start_date) as missing
    from public.shifts s
    where s.end_date >= public.uk_today() and s.booked < s.places and s.cancelled_at is null
      and exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'worker')
      and not exists (select 1 from public.bookings b where b.shift_id = s.id and b.worker_id = auth.uid())
  )
  select json_build_object(
    'count', (select count(*) from hidden where cardinality(missing) > 0),
    'missing', (select coalesce(json_agg(distinct m), '[]') from hidden, unnest(missing) m));
$$;

-- Booking (and accepting an offer) needs the right to work photo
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

revoke execute on function public.delete_shift(uuid), public.join_shift(uuid), public.accept_proposal(uuid) from public, anon;
grant execute on function public.delete_shift(uuid), public.join_shift(uuid), public.accept_proposal(uuid) to authenticated;

commit;
