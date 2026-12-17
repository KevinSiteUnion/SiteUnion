-- SiteUnion: reminder two days before a booked shift.
-- Run once in the Supabase SQL Editor (after alert_links.sql). It is safe to run twice.
-- Two days before, at 6pm UK time, each booked worker with phone alerts on gets one alert:
-- cancelling that day is still free (a late cancellation starts the day before the shift).

begin;

create extension if not exists pg_cron;

-- Remembers which bookings already had a reminder, so nobody gets it twice
create table if not exists public.shift_reminders (
  booking_id uuid not null references public.bookings (id) on delete cascade,
  kind text not null,
  created_at timestamptz not null default now(),
  primary key (booking_id, kind)
);
alter table public.shift_reminders enable row level security;
revoke all on public.shift_reminders from anon, authenticated;

create or replace function public.queue_shift_reminders() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  r record;
  n integer := 0;
begin
  -- The job runs every hour; only act at 6pm UK time (this follows summer and winter time)
  if extract(hour from (now() at time zone 'Europe/London')) <> 18 then return 0; end if;
  for r in
    with due as (
      insert into public.shift_reminders (booking_id, kind)
      select b.id, 'two_days'
      from public.bookings b join public.shifts s on s.id = b.shift_id
      where b.status = 'booked' and b.attendance is null and s.cancelled_at is null
        and s.start_date = public.uk_today() + 2
      on conflict do nothing
      returning booking_id
    )
    select b.worker_id, s.id as shift_id, s.role, s.location, s.start_date
    from due d
    join public.bookings b on b.id = d.booking_id
    join public.shifts s on s.id = b.shift_id
  loop
    perform public.queue_alert(r.worker_id, 'Your shift is in 2 days',
      r.role || ' in ' || r.location || ', ' || to_char(r.start_date, 'FMDy FMDD Mon')
        || '. Need to cancel? Do it today and your score stays the same.',
      'shift:' || r.shift_id);
    n := n + 1;
  end loop;
  return n;
end;
$$;

revoke execute on function public.queue_shift_reminders() from public, anon, authenticated;

select cron.schedule('shift-reminders', '0 * * * *', 'select public.queue_shift_reminders()');

commit;
