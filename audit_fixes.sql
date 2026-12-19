-- SiteUnion: fixes from the December 2026 audit.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Safe to run again. Changes no data.

-- 1. A new shift can't start in the past, even if someone skips the app and calls the database directly.
--    (The app already blocked this. Direct offers and Edit shift already checked it too.)
create or replace function public.check_shift_dates() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.start_date < public.uk_today() then raise exception 'A shift can''t start in the past.'; end if;
  return new;
end;
$$;
drop trigger if exists check_shift_dates on public.shifts;
create trigger check_shift_dates before insert on public.shifts
  for each row execute function public.check_shift_dates();

-- 2. Indexes on the columns the app looks things up by. Measured with 150 workers and 1,200 bookings:
--    posting a shift went from about 1.7 seconds to 0.02 seconds.
create index if not exists shifts_agency_id_idx on public.shifts (agency_id);
create index if not exists bookings_worker_id_idx on public.bookings (worker_id);
create index if not exists attendance_records_worker_id_idx on public.attendance_records (worker_id);
create index if not exists attendance_records_booking_id_idx on public.attendance_records (booking_id);
create index if not exists documents_worker_id_idx on public.documents (worker_id);
create index if not exists unavailability_worker_id_idx on public.unavailability (worker_id);
create index if not exists alerts_user_id_idx on public.alerts (user_id);
create index if not exists push_subscriptions_user_id_idx on public.push_subscriptions (user_id);
create index if not exists rtw_checks_worker_id_idx on public.rtw_checks (worker_id);
create index if not exists profiles_agency_id_idx on public.profiles (agency_id);
create index if not exists messages_sender_id_idx on public.messages (sender_id);
create index if not exists saved_workers_worker_id_idx on public.saved_workers (worker_id);
create index if not exists activity_agency_id_idx on public.activity (agency_id);
create index if not exists proposals_shift_id_idx on public.proposals (shift_id);
create index if not exists shift_changes_shift_id_idx on public.shift_changes (shift_id);

-- 3. Housekeeping: signed-out visitors don't need to be able to call internal trigger functions.
--    (They couldn't do anything with them anyway; this just tidies the security warnings.)
--    The sign-up function (handle_new_user) is left alone on purpose, so sign-ups can't be affected.
revoke execute on function public.alert_booking(), public.alert_document(), public.alert_message(),
  public.alert_new_shift(), public.alert_no_show(), public.count_booked(),
  public.log_shift(), public.reset_booked(), public.set_agency_name(), public.set_start_time(),
  public.wake_sender(), public.check_shift_dates(), public.check_min_score()
  from public, anon;
