-- SiteUnion database setup, step 6: attendance and Reliability Score.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
--
-- The score starts at 100. Completed shift +5 (never above 100),
-- late cancellation -10, no-show -20. "Late" means the day before the shift or after.
-- Emergencies waiting for a decision or approved don't count.
-- Agency cancellations and rejections never count.

begin;

-- Kept separate from "status", so marking attendance doesn't free up the place
alter table public.bookings add column attendance text check (attendance in ('completed', 'no_show'));

-- The history the score is worked out from. Only the functions below can change it.
create table public.attendance_records (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.bookings (id) on delete cascade,
  worker_id uuid not null references public.profiles (id) on delete cascade,
  kind text not null check (kind in ('completed', 'no_show', 'late_cancel')),
  emergency text check (emergency in ('pending', 'approved', 'declined')),
  emergency_type text,
  explanation text,
  dispute text,
  created_at timestamptz not null default now()
);
alter table public.attendance_records enable row level security;
revoke all on public.attendance_records from anon, authenticated;
grant select on public.attendance_records to authenticated;
create policy "Read own records" on public.attendance_records
  for select to authenticated using (worker_id = (select auth.uid()));

create function public.uk_today() returns date
language sql stable set search_path = '' as $$ select (now() at time zone 'Europe/London')::date $$;

create function public.reliability(p_worker uuid, out score int, out completed int,
  out no_shows int, out late_cancels int, out flagged boolean)
language plpgsql stable security definer set search_path = '' as $$
declare r record;
begin
  score := 100; completed := 0; no_shows := 0; late_cancels := 0;
  for r in select kind, emergency from public.attendance_records
           where worker_id = p_worker order by created_at, id loop
    if r.kind = 'completed' then
      completed := completed + 1; score := least(score + 5, 100);
    elsif r.kind = 'no_show' then
      no_shows := no_shows + 1; score := greatest(score - 20, 0);
    elsif r.emergency is null or r.emergency = 'declined' then
      late_cancels := late_cancels + 1; score := greatest(score - 10, 0);
    end if;
  end loop;
  -- 3 or more emergency claims in 90 days gets flagged for a closer look
  select count(*) >= 3 into flagged from public.attendance_records
  where worker_id = p_worker and emergency is not null and created_at > now() - interval '90 days';
end;
$$;

create function public.my_reliability() returns json
language sql stable security definer set search_path = '' as $$
  select to_json(r) from public.reliability(auth.uid()) r;
$$;

-- A no-show no longer holds the place
create or replace function public.count_booked() returns trigger
language plpgsql security definer set search_path = '' as $$
declare target uuid := coalesce(new.shift_id, old.shift_id);
begin
  update public.shifts set booked =
    (select count(*) from public.bookings
     where shift_id = target and status = 'booked' and attendance is distinct from 'no_show')
  where id = target;
  return null;
end;
$$;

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

drop function public.cancel_booking(uuid, text);
create function public.cancel_booking(p_booking uuid, p_reason text, p_emergency text default null) returns void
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
  if public.uk_today() >= s.start_date - 1 then
    insert into public.attendance_records (booking_id, worker_id, kind, emergency, emergency_type, explanation)
    values (p_booking, b.worker_id, 'late_cancel',
      case when p_emergency is not null then 'pending' end, p_emergency, left(trim(p_reason), 500));
  end if;
end;
$$;

create or replace function public.reject_booking(p_booking uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if char_length(trim(coalesce(p_reason, ''))) = 0 then raise exception 'Please give a reason.'; end if;
  update public.bookings b set status = 'rejected', reason = left(trim(p_reason), 500), changed_at = now()
  from public.shifts s
  where b.id = p_booking and b.shift_id = s.id and s.agency_id = auth.uid()
    and b.status = 'booked' and b.attendance is null;
  if not found then raise exception 'Booking not found.'; end if;
end;
$$;

-- Agency marks who turned up. p_result empty = undo a mistake.
create function public.mark_attendance(p_booking uuid, p_result text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  b public.bookings;
  s public.shifts;
begin
  select bk.* into b from public.bookings bk join public.shifts sh on sh.id = bk.shift_id
  where bk.id = p_booking and sh.agency_id = auth.uid() and bk.status = 'booked' for update of bk;
  if not found then raise exception 'Booking not found.'; end if;
  select * into s from public.shifts where id = b.shift_id;
  if p_result = 'completed' and public.uk_today() < s.end_date then
    raise exception 'You can mark this completed from the last day of the shift.'; end if;
  if p_result = 'no_show' and public.uk_today() < s.start_date then
    raise exception 'This shift hasn''t started yet.'; end if;

  delete from public.attendance_records where booking_id = p_booking and kind in ('completed', 'no_show');
  update public.bookings set attendance = p_result, changed_at = now() where id = p_booking;
  if p_result is not null then
    insert into public.attendance_records (booking_id, worker_id, kind) values (p_booking, b.worker_id, p_result);
  end if;
end;
$$;

create function public.dispute_record(p_record uuid, p_text text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if char_length(trim(coalesce(p_text, ''))) = 0 then raise exception 'Please say what is wrong.'; end if;
  update public.attendance_records set dispute = left(trim(p_text), 500)
  where id = p_record and worker_id = auth.uid() and kind <> 'completed';
  if not found then raise exception 'Record not found.'; end if;
end;
$$;

-- Agency answers an emergency claim, or removes a record the worker disputed
create function public.review_record(p_record uuid, p_action text) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.attendance_records;
begin
  select rec.* into r from public.attendance_records rec
  join public.bookings b on b.id = rec.booking_id
  join public.shifts s on s.id = b.shift_id
  where rec.id = p_record and s.agency_id = auth.uid() for update of rec;
  if not found then raise exception 'Record not found.'; end if;

  if p_action in ('approve', 'decline') and r.emergency is not null then
    update public.attendance_records
    set emergency = case p_action when 'approve' then 'approved' else 'declined' end where id = p_record;
  elsif p_action = 'remove' and r.dispute is not null then
    delete from public.attendance_records where id = p_record;
    if r.kind = 'no_show' then update public.bookings set attendance = null where id = r.booking_id; end if;
  else
    raise exception 'That can''t be done for this record.';
  end if;
end;
$$;

-- What an agency sees about people on its own shifts. Contact details and score only while booked.
drop function public.agency_bookings();
create function public.agency_bookings()
returns table (id uuid, shift_id uuid, status text, reason text, full_name text,
               email text, postcode_area text, job_roles text[],
               attendance text, score json, history json, records json)
language sql security definer set search_path = '' as $$
  select b.id, b.shift_id, b.status, b.reason, p.full_name,
    case when b.status = 'booked' then u.email::text end,
    case when b.status = 'booked' then w.postcode_area end,
    case when b.status = 'booked' then w.job_roles end,
    b.attendance,
    case when b.status = 'booked' then (select to_json(r) from public.reliability(b.worker_id) r) end,
    -- Dates and outcomes only, so one agency can't see another agency's details
    case when b.status = 'booked' then (
      select json_agg(h) from (
        select (created_at at time zone 'Europe/London')::date as day, kind, emergency
        from public.attendance_records where worker_id = b.worker_id
        order by created_at desc limit 10) h) end,
    (select json_agg(x order by x.created_at) from public.attendance_records x where x.booking_id = b.id)
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = auth.uid()
  join public.profiles p on p.id = b.worker_id
  join auth.users u on u.id = b.worker_id
  left join public.worker_profiles w on w.id = b.worker_id
  order by b.booked_at;
$$;

revoke execute on function public.uk_today(), public.reliability(uuid), public.my_reliability(),
  public.cancel_booking(uuid, text, text), public.mark_attendance(uuid, text),
  public.dispute_record(uuid, text), public.review_record(uuid, text), public.agency_bookings()
  from public, anon, authenticated;
grant execute on function public.my_reliability(), public.cancel_booking(uuid, text, text),
  public.mark_attendance(uuid, text), public.dispute_record(uuid, text),
  public.review_record(uuid, text), public.agency_bookings() to authenticated;

commit;
