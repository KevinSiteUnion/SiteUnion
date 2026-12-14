-- SiteUnion database setup, step 5: booking.
-- Run once in Supabase: SQL Editor > New query > paste > Run.

-- How many places are taken on each shift (only the database changes this)
alter table public.shifts add column booked int not null default 0;
create function public.reset_booked() returns trigger
language plpgsql set search_path = '' as $$
begin new.booked := 0; return new; end; $$;
create trigger reset_booked before insert on public.shifts
  for each row execute function public.reset_booked();

create table public.bookings (
  id uuid primary key default gen_random_uuid(),
  -- "restrict" stops a shift with booking records being deleted
  shift_id uuid not null references public.shifts (id) on delete restrict,
  worker_id uuid not null references public.profiles (id) on delete cascade,
  status text not null default 'booked' check (status in ('booked', 'cancelled', 'rejected')),
  reason text,
  booked_at timestamptz not null default now(),
  changed_at timestamptz,
  unique (shift_id, worker_id)
);

-- Workers can read their own bookings. All changes go through the functions below.
alter table public.bookings enable row level security;
revoke all on public.bookings from anon, authenticated;
grant select on public.bookings to authenticated;
create policy "Read own bookings" on public.bookings
  for select to authenticated using (worker_id = (select auth.uid()));

create function public.count_booked() returns trigger
language plpgsql security definer set search_path = '' as $$
declare target uuid := coalesce(new.shift_id, old.shift_id);
begin
  update public.shifts set booked =
    (select count(*) from public.bookings where shift_id = target and status = 'booked')
  where id = target;
  return null;
end;
$$;
create trigger count_booked after insert or update or delete on public.bookings
  for each row execute function public.count_booked();

-- Join: reserves the place immediately, with no approval step
create function public.join_shift(p_shift uuid) returns void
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

  select * into s from public.shifts where id = p_shift for update;
  if not found or s.end_date < current_date then raise exception 'This shift is no longer available.'; end if;

  select status into old_status from public.bookings where shift_id = p_shift and worker_id = me;
  if old_status = 'booked' then raise exception 'You have already booked this shift.'; end if;
  if old_status = 'rejected' then raise exception 'The agency has removed you from this shift.'; end if;
  if s.booked >= s.places then raise exception 'Sorry, this shift is now full.'; end if;
  if exists (select 1 from public.bookings b join public.shifts o on o.id = b.shift_id
             where b.worker_id = me and b.status = 'booked'
               and o.start_date <= s.end_date and o.end_date >= s.start_date) then
    raise exception 'You already have a shift booked on those dates.'; end if;

  insert into public.bookings (shift_id, worker_id) values (p_shift, me)
  on conflict (shift_id, worker_id)
  do update set status = 'booked', reason = null, booked_at = now(), changed_at = null;
end;
$$;

create function public.cancel_booking(p_booking uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if char_length(trim(coalesce(p_reason, ''))) = 0 then raise exception 'Please give a reason.'; end if;
  update public.bookings set status = 'cancelled', reason = left(trim(p_reason), 500), changed_at = now()
  where id = p_booking and worker_id = auth.uid() and status = 'booked';
  if not found then raise exception 'Booking not found.'; end if;
end;
$$;

-- Reject: a reason is required, and the place reopens
create function public.reject_booking(p_booking uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if char_length(trim(coalesce(p_reason, ''))) = 0 then raise exception 'Please give a reason.'; end if;
  update public.bookings b set status = 'rejected', reason = left(trim(p_reason), 500), changed_at = now()
  from public.shifts s
  where b.id = p_booking and b.shift_id = s.id and s.agency_id = auth.uid() and b.status = 'booked';
  if not found then raise exception 'Booking not found.'; end if;
end;
$$;

-- What an agency sees about people on its own shifts. Contact details only while booked.
create function public.agency_bookings()
returns table (id uuid, shift_id uuid, status text, reason text, full_name text,
               email text, postcode_area text, job_roles text[])
language sql security definer set search_path = '' as $$
  select b.id, b.shift_id, b.status, b.reason, p.full_name,
    case when b.status = 'booked' then u.email::text end,
    case when b.status = 'booked' then w.postcode_area end,
    case when b.status = 'booked' then w.job_roles end
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = auth.uid()
  join public.profiles p on p.id = b.worker_id
  join auth.users u on u.id = b.worker_id
  left join public.worker_profiles w on w.id = b.worker_id
  order by b.booked_at;
$$;

revoke execute on function public.join_shift(uuid), public.cancel_booking(uuid, text),
  public.reject_booking(uuid, text), public.agency_bookings() from public, anon;
grant execute on function public.join_shift(uuid), public.cancel_booking(uuid, text),
  public.reject_booking(uuid, text), public.agency_bookings() to authenticated;
