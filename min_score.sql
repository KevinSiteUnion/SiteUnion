-- SiteUnion: Minimum Reliability Score on a shift.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
--
-- Growth agencies can ask for 60 to 75, Enterprise up to 90. Pilot and Starter can't use it.
-- Workers below the minimum still see the shift, they just can't book it.
-- Direct offers ignore it, because the agency picked that worker.
-- Workers who already booked keep their place if the minimum changes later.

alter table public.shifts add column if not exists min_score int
  check (min_score is null or (min_score between 60 and 90 and min_score % 5 = 0));

-- The highest minimum an agency's plan allows (0 = can't use it)
create or replace function public.max_min_score(p_agency uuid) returns int
language sql stable security definer set search_path = '' as $$
  select coalesce((select case plan when 'enterprise' then 90 when 'growth' then 75 else 0 end
                   from public.profiles where id = p_agency), 0);
$$;

create or replace function public.check_min_score() returns trigger
language plpgsql security definer set search_path = '' as $$
declare top int;
begin
  if new.min_score is not null then
    if new.visibility is distinct from 'public' then new.min_score := null; return new; end if;
    top := public.max_min_score(new.agency_id);
    if top = 0 then raise exception 'A minimum Reliability Score comes with the Growth and Enterprise plans.'; end if;
    if new.min_score > top then raise exception 'Your plan allows a minimum Reliability Score of up to %.', top; end if;
  end if;
  return new;
end;
$$;
drop trigger if exists check_min_score on public.shifts;
create trigger check_min_score before insert or update of min_score on public.shifts
  for each row execute function public.check_min_score();

-- Change the minimum on a shift (from Edit shift)
create or replace function public.set_shift_min_score(p_shift uuid, p_min int) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.shifts;
begin
  select * into s from public.shifts where id = p_shift for update;
  if not found or s.agency_id is distinct from public.my_agency() then raise exception 'Shift not found.'; end if;
  if s.cancelled_at is not null or s.visibility <> 'public' then raise exception 'This shift can''t be changed.'; end if;
  update public.shifts set min_score = p_min where id = p_shift;
end;
$$;

-- Booking: the same as before, plus the minimum score check
create or replace function public.join_shift(p_shift uuid) returns void
language plpgsql security definer set search_path = '' as $$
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

revoke execute on function public.max_min_score(uuid), public.check_min_score(), public.set_shift_min_score(uuid, int)
  from public, anon, authenticated;
grant execute on function public.set_shift_min_score(uuid, int) to authenticated;
