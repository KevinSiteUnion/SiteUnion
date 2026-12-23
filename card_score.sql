-- Version 96
-- 1. Shifts that need a card are shown to every worker. Workers without the card can see them but can't book.
-- 2. New workers (fewer than 3 finished shifts, no no-shows or late cancels) can't book minimum-score shifts yet,
--    and don't get "New shift" alerts for them.

-- 1. Workers see every public shift. Booking still checks the cards (join_shift).
drop policy "Read shifts" on public.shifts;
create policy "Read shifts" on public.shifts for select to authenticated using (
  agency_id = (select public.my_agency())
  or (
    exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.account_type = 'worker')
    and (
      (visibility = 'public' and cancelled_at is null)
      or exists (select 1 from public.bookings b where b.shift_id = shifts.id and b.worker_id = (select auth.uid()))
    )
  )
);

-- True when this worker still shows as New: fewer than 3 finished shifts and a clean record
create or replace function public.is_new_worker(p_worker uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select r.completed < 3 and r.no_shows = 0 and r.late_cancels = 0 from public.reliability(p_worker) r;
$$;
revoke execute on function public.is_new_worker(uuid) from public, anon;

-- 2. Booking: new workers wait for 3 finished shifts before minimum-score shifts
create or replace function public.join_shift(p_shift uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  s public.shifts;
  old_status text;
  missing text[];
  mine int;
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
  if s.min_score is not null then
    if public.is_new_worker(me) then
      raise exception 'This shift needs a Reliability Score of % or higher. New workers can book it after 3 finished shifts.', s.min_score; end if;
    select score into mine from public.reliability(me);
    if mine < s.min_score then
      raise exception 'This shift needs a Reliability Score of % or higher. Yours is %.', s.min_score, mine; end if;
  end if;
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

-- "New shift" alerts: only workers who could actually book it
create or replace function public.alert_new_shift()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.visibility <> 'public' then return null; end if;
  perform public.queue_alert(w.id, 'New shift: ' || new.role,
    new.location || ' · £' || to_char(new.pay_rate, 'FM990.00') || '/hr · from ' || to_char(new.start_date, 'FMDy FMDD Mon'),
    'shift:' || new.id)
  from public.worker_profiles w
  where new.role = any (w.job_roles)
    and (w.min_rate is null or new.pay_rate >= w.min_rate)
    and coalesce(round(public.miles_between(w.postcode_area, new.location)) <= w.travel_miles, true)
    and (new.min_score is null or (not public.is_new_worker(w.id) and (select r.score from public.reliability(w.id) r) >= new.min_score))
    and not exists (
      select 1 from public.card_kinds k
      where lower(k.name) in (select lower(trim(r)) from unnest(string_to_array(new.requirements, ',')) r)
        and not exists (select 1 from public.documents d
          where d.worker_id = w.id and d.status = 'verified' and lower(d.kind) = lower(k.name)
            and (d.expires_on is null or d.expires_on >= greatest(new.start_date, public.uk_today()))))
    and not exists (select 1 from public.unavailability u
      where u.worker_id = w.id and u.from_date <= new.end_date and u.to_date >= new.start_date)
    and not exists (select 1 from public.bookings b join public.shifts o on o.id = b.shift_id
      where b.worker_id = w.id and b.status = 'booked' and o.start_date <= new.end_date and o.end_date >= new.start_date);
  return null;
end;
$$;
revoke execute on function public.alert_new_shift() from public, anon;
