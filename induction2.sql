-- Version 79 additions to the site contact and induction feature.
-- 1) The agency can read back what it saved, so it can edit it.
-- 2) Someone who books INSIDE the 24 hours gets the "details unlocked" notification straight away.
-- Safe to run again. It changes no existing data.
begin;

create or replace function public.agency_site_info(p_shift uuid)
returns table (contact_name text, contact_phone text, induction_type text, induction_url text,
               file_path text, instructions text)
language sql stable security definer set search_path = '' as $$
  select i.contact_name, i.contact_phone, i.induction_type, i.induction_url, i.file_path, i.instructions
  from public.shift_site_info i
  join public.shifts s on s.id = i.shift_id
  where i.shift_id = p_shift and s.agency_id = public.my_agency();
$$;
revoke execute on function public.agency_site_info(uuid) from public, anon;
grant execute on function public.agency_site_info(uuid) to authenticated;

create or replace function public.notify_late_booking() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  select s.id, s.role, s.location, i.induction_type into r
  from public.shifts s join public.shift_site_info i on i.shift_id = s.id
  where s.id = new.shift_id and s.cancelled_at is null
    and public.induction_release(s.start_date, s.start_time) <= now()
    and (s.start_date + coalesce(s.start_time, time '07:00')) at time zone 'Europe/London' > now();
  if not found then return null; end if;
  insert into public.shift_reminders (booking_id, kind) values (new.id, 'induction') on conflict do nothing;
  if found then
    perform public.queue_alert(new.worker_id, 'Your site details are unlocked',
      r.role || ' in ' || r.location || '. '
        || case when r.induction_type = 'none' then 'Tap to see your site contact.'
                else 'Tap to see your site contact and complete your induction.' end,
      'shift:' || r.id);
  end if;
  return null;
end;
$$;
revoke execute on function public.notify_late_booking() from public, anon, authenticated;

drop trigger if exists notify_late_booking_ins on public.bookings;
create trigger notify_late_booking_ins after insert on public.bookings
  for each row when (new.status = 'booked') execute function public.notify_late_booking();
drop trigger if exists notify_late_booking_upd on public.bookings;
create trigger notify_late_booking_upd after update of status on public.bookings
  for each row when (old.status is distinct from 'booked' and new.status = 'booked')
  execute function public.notify_late_booking();

commit;
