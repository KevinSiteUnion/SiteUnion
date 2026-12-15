-- SiteUnion database setup, step 8: right to work.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
--
-- SiteUnion stores no passports and no share codes. It records that a worker says they can
-- work in the UK, and that an agency says it has done the official check.

begin;

-- What the worker confirms about themselves
create table public.rtw_declarations (
  worker_id uuid primary key references public.profiles (id) on delete cascade,
  proof text not null check (proof in ('British or Irish passport', 'Home Office share code', 'Other documents')),
  declared_at timestamptz not null default now()
);

-- One check per agency and worker, so it is remembered for every later shift
create table public.rtw_checks (
  agency_id uuid not null references public.profiles (id) on delete cascade,
  worker_id uuid not null references public.profiles (id) on delete cascade,
  method text not null check (method in ('Original documents', 'Home Office share code', 'Approved digital check')),
  checked_on date not null,
  recheck_on date,
  primary key (agency_id, worker_id)
);

-- People can read their own rows. All changes go through the functions below.
alter table public.rtw_declarations enable row level security;
alter table public.rtw_checks enable row level security;
revoke all on public.rtw_declarations, public.rtw_checks from anon, authenticated;
grant select on public.rtw_declarations, public.rtw_checks to authenticated;
create policy "Read own declaration" on public.rtw_declarations
  for select to authenticated using (worker_id = (select auth.uid()));
create policy "Read own checks" on public.rtw_checks
  for select to authenticated using ((select auth.uid()) in (worker_id, agency_id));

create function public.declare_right_to_work(p_proof text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.profiles where id = auth.uid() and account_type = 'worker') then
    raise exception 'Only workers can do this.'; end if;
  insert into public.rtw_declarations (worker_id, proof) values (auth.uid(), p_proof)
  on conflict (worker_id) do update set proof = excluded.proof, declared_at = now();
end;
$$;

-- An agency records its check. Only for someone currently booked on one of its shifts.
create function public.mark_right_to_work(p_booking uuid, p_method text, p_recheck date default null) returns void
language plpgsql security definer set search_path = '' as $$
declare
  today date := (now() at time zone 'Europe/London')::date;
  worker uuid;
begin
  select b.worker_id into worker from public.bookings b
  join public.shifts s on s.id = b.shift_id
  join public.profiles p on p.id = s.agency_id and p.approved
  where b.id = p_booking and s.agency_id = auth.uid() and b.status = 'booked';
  if not found then raise exception 'Booking not found.'; end if;
  if p_recheck <= today then raise exception 'The check-again date must be in the future.'; end if;
  insert into public.rtw_checks (agency_id, worker_id, method, checked_on, recheck_on)
  values (auth.uid(), worker, p_method, today, p_recheck)
  on conflict (agency_id, worker_id)
  do update set method = excluded.method, checked_on = excluded.checked_on, recheck_on = excluded.recheck_on;
end;
$$;

create function public.remove_right_to_work(p_booking uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.rtw_checks c using public.bookings b, public.shifts s
  where b.id = p_booking and s.id = b.shift_id and s.agency_id = auth.uid()
    and c.agency_id = auth.uid() and c.worker_id = b.worker_id;
  if not found then raise exception 'No check to remove.'; end if;
end;
$$;

-- What an agency sees for people booked on its shifts
create function public.booking_right_to_work()
returns table (booking_id uuid, proof text, method text, checked_on date, recheck_on date)
language sql stable security definer set search_path = '' as $$
  select b.id, d.proof, c.method, c.checked_on, c.recheck_on
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = auth.uid()
  left join public.rtw_declarations d on d.worker_id = b.worker_id
  left join public.rtw_checks c on c.worker_id = b.worker_id and c.agency_id = auth.uid()
  where b.status = 'booked';
$$;

-- Joining now also needs the worker's confirmation
create or replace function public.join_shift(p_shift uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  s public.shifts;
  old_status text;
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

revoke execute on function public.declare_right_to_work(text), public.mark_right_to_work(uuid, text, date),
  public.remove_right_to_work(uuid), public.booking_right_to_work() from public, anon;
grant execute on function public.declare_right_to_work(text), public.mark_right_to_work(uuid, text, date),
  public.remove_right_to_work(uuid), public.booking_right_to_work() to authenticated;

commit;
