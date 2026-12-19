-- Version 81: agencies can edit a shift after posting it.
-- 1) edit_shift(): change anything, before the shift starts.
--    Places can't go below the number already booked, and pay can't go down once anyone has booked.
-- 2) Booked workers are told what changed (a box in My Shifts and a phone alert).
-- 3) A worker whose shift was changed can cancel it without losing Reliability Score.
-- Safe to run again. It changes no existing data.
begin;

create table if not exists public.shift_changes (
  booking_id uuid primary key references public.bookings(id) on delete cascade,
  shift_id uuid not null references public.shifts(id) on delete cascade,
  worker_id uuid not null,
  changes jsonb not null default '[]'::jsonb,   -- [["Date","Mon 21 Dec","Tue 22 Dec"], ...]
  changed_at timestamptz not null default now(),
  seen_at timestamptz
);
alter table public.shift_changes enable row level security;
-- No direct access: everything goes through the functions below.
revoke all on public.shift_changes from anon, authenticated;

create or replace function public.edit_shift(
  p_shift uuid, p_role text, p_client_name text, p_location text, p_pay_rate numeric,
  p_pay_frequency text, p_job_type text, p_start_date date, p_end_date date, p_hours text,
  p_places int, p_requirements text, p_duties text, p_safety_risks text, p_expenses text)
returns int
language plpgsql security definer set search_path = '' as $$
declare
  a uuid := public.my_agency();
  s public.shifts;
  n public.shifts;
  ch jsonb := '[]'::jsonb;
  booked_now int;
  told int := 0;
  r record;
  d text;
begin
  if a is null then raise exception 'Only approved agencies can do this.'; end if;
  select * into s from public.shifts where id = p_shift and agency_id = a for update;
  if not found then raise exception 'Shift not found.'; end if;
  if s.cancelled_at is not null then raise exception 'This shift was deleted, so it can''t be changed.'; end if;
  if s.visibility = 'direct' then raise exception 'Direct offers can''t be edited.'; end if;
  if public.uk_today() >= s.start_date then raise exception 'This shift has started, so it can''t be changed.'; end if;
  if p_start_date is null or p_end_date is null or p_end_date < p_start_date then raise exception 'The end date is before the start date.'; end if;
  if p_start_date < public.uk_today() then raise exception 'The start date is in the past.'; end if;
  select count(*) into booked_now from public.bookings where shift_id = p_shift and status = 'booked';
  if p_places is null or p_places < greatest(booked_now, 1) then
    raise exception 'There are % workers booked, so you need at least % places.', booked_now, greatest(booked_now, 1); end if;
  if booked_now > 0 and p_pay_rate < s.pay_rate then
    raise exception 'Workers have already booked, so the pay can''t go down.'; end if;

  update public.shifts set role = trim(p_role), client_name = trim(p_client_name), location = trim(p_location),
    pay_rate = p_pay_rate, pay_frequency = p_pay_frequency, job_type = p_job_type,
    start_date = p_start_date, end_date = p_end_date, hours = trim(p_hours), places = p_places,
    requirements = trim(p_requirements), duties = trim(p_duties),
    safety_risks = trim(coalesce(p_safety_risks, '')), expenses = trim(coalesce(p_expenses, '')),
    start_time = public.parse_start_time(trim(p_hours))
  where id = p_shift returning * into n;

  -- What booked workers need to know. Places don't matter to them.
  d := 'Dy FMDD Mon';
  if n.start_date <> s.start_date or n.end_date <> s.end_date then
    ch := ch || jsonb_build_array(jsonb_build_array('Date',
      to_char(s.start_date, d) || case when s.end_date <> s.start_date then ' – ' || to_char(s.end_date, d) else '' end,
      to_char(n.start_date, d) || case when n.end_date <> n.start_date then ' – ' || to_char(n.end_date, d) else '' end)); end if;
  if n.hours is distinct from s.hours then ch := ch || jsonb_build_array(jsonb_build_array('Times', s.hours, n.hours)); end if;
  if n.location is distinct from s.location then ch := ch || jsonb_build_array(jsonb_build_array('Location', s.location, n.location)); end if;
  if n.pay_rate <> s.pay_rate then ch := ch || jsonb_build_array(jsonb_build_array('Pay',
    '£' || to_char(s.pay_rate, 'FM999990.00') || '/hr', '£' || to_char(n.pay_rate, 'FM999990.00') || '/hr')); end if;
  if n.pay_frequency is distinct from s.pay_frequency then ch := ch || jsonb_build_array(jsonb_build_array('Paid', s.pay_frequency, n.pay_frequency)); end if;
  if n.role is distinct from s.role then ch := ch || jsonb_build_array(jsonb_build_array('Role', s.role, n.role)); end if;
  if n.client_name is distinct from s.client_name then ch := ch || jsonb_build_array(jsonb_build_array('Client', s.client_name, n.client_name)); end if;
  if n.job_type is distinct from s.job_type then ch := ch || jsonb_build_array(jsonb_build_array('Job type', s.job_type, n.job_type)); end if;
  if n.requirements is distinct from s.requirements then ch := ch || jsonb_build_array(jsonb_build_array('Cards needed', s.requirements, n.requirements)); end if;
  if n.duties is distinct from s.duties then ch := ch || jsonb_build_array(jsonb_build_array('What the work involves', null, null)); end if;
  if n.safety_risks is distinct from s.safety_risks then ch := ch || jsonb_build_array(jsonb_build_array('Safety risks', null, null)); end if;
  if n.expenses is distinct from s.expenses then ch := ch || jsonb_build_array(jsonb_build_array('Expenses', null, null)); end if;

  if jsonb_array_length(ch) > 0 then
    for r in select id, worker_id from public.bookings where shift_id = p_shift and status = 'booked' loop
      insert into public.shift_changes (booking_id, shift_id, worker_id, changes, changed_at, seen_at)
      values (r.id, p_shift, r.worker_id, ch, now(), null)
      on conflict (booking_id) do update set
        -- Keep earlier changes they haven't seen yet, newest last
        changes = case when public.shift_changes.seen_at is null then public.shift_changes.changes || excluded.changes else excluded.changes end,
        changed_at = now(), seen_at = null;
      perform public.queue_alert(r.worker_id, 'Your shift was changed',
        s.agency_name || ' changed your ' || n.role || ' shift in ' || n.location || '. Tap to see what changed.', 'shift:' || p_shift);
      told := told + 1;
    end loop;
  end if;
  perform public.log_activity('edited the shift ' || n.role || ' in ' || n.location);
  return told;
end;
$$;
revoke execute on function public.edit_shift(uuid, text, text, text, numeric, text, text, date, date, text, int, text, text, text, text) from public, anon;
grant execute on function public.edit_shift(uuid, text, text, text, numeric, text, text, date, date, text, int, text, text, text, text) to authenticated;

-- The worker's own change notes
create or replace function public.my_shift_changes()
returns table (booking_id uuid, changes jsonb, changed_at timestamptz, seen_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select c.booking_id, c.changes, c.changed_at, c.seen_at from public.shift_changes c
  join public.bookings b on b.id = c.booking_id
  where c.worker_id = auth.uid() and b.status = 'booked';
$$;
revoke execute on function public.my_shift_changes() from public, anon;
grant execute on function public.my_shift_changes() to authenticated;

create or replace function public.seen_shift_change(p_booking uuid) returns void
language sql security definer set search_path = '' as $$
  update public.shift_changes set seen_at = now() where booking_id = p_booking and worker_id = auth.uid();
$$;
revoke execute on function public.seen_shift_change(uuid) from public, anon;
grant execute on function public.seen_shift_change(uuid) to authenticated;

-- Cancelling: unchanged, except a shift the agency changed never counts as a late cancellation
create or replace function public.cancel_booking(p_booking uuid, p_reason text, p_emergency text default null)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  b public.bookings;
  s public.shifts;
begin
  if char_length(trim(coalesce(p_reason, ''))) = 0 then raise exception 'Please give a reason.'; end if;
  if p_emergency not in ('Illness', 'Family emergency', 'Other emergency') then
    raise exception 'Unknown emergency type.'; end if;
  select * into b from public.bookings
  where id = p_booking and worker_id = auth.uid() and status = 'booked' and attendance is null for update;
  if not found then raise exception 'Booking not found.'; end if;
  select * into s from public.shifts where id = b.shift_id;
  if s.end_date < public.uk_today() then raise exception 'This shift has finished, so it can''t be cancelled.'; end if;

  update public.bookings set status = 'cancelled', reason = left(trim(p_reason), 500), changed_at = now()
  where id = p_booking;
  if public.uk_today() >= s.start_date - 1
     and not exists (select 1 from public.shift_changes c where c.booking_id = p_booking) then
    insert into public.attendance_records (booking_id, worker_id, kind, emergency, emergency_type, explanation)
    values (p_booking, b.worker_id, 'late_cancel',
      case when p_emergency is not null then 'pending' end, p_emergency, left(trim(p_reason), 500));
  end if;
end;
$$;

commit;
