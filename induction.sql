-- SiteUnion: site contact and site induction, released 24 hours before the shift.
-- Run once in the Supabase SQL Editor (after reminders.sql). It is safe to run twice.
--
-- What it does:
--  * An agency adds a site contact (name + phone) and a site induction (link, QR code photo,
--    PDF, or none) when it posts a shift.
--  * Nobody except that agency's team can read them directly. A worker only gets them through
--    my_site_info(), and only while they hold a booked place.
--  * The site contact AND the induction link / QR code / PDF are released together, 24 hours
--    before the shift starts (UK time). The time is worked out each time it is asked for, so
--    nothing can be late or missed. The worker gets a notification when they unlock.
--  * Cancelling (or being removed) closes access straight away, including the stored file.
--  * The worker says they have done it, the agency confirms it.

begin;

---------------------------------------------------------------- Start time of each shift

alter table public.shifts add column if not exists start_time time;

-- Reads the first time in the hours text, e.g. "Mon-Fri, 7:30am - 4:30pm" gives 07:30
create or replace function public.parse_start_time(h text) returns time
language sql immutable set search_path = '' as $$
  select case when m is null or m[1]::int not between 1 and 12 then null
    else ((case when lower(m[3]) = 'pm' and m[1]::int < 12 then m[1]::int + 12
                when lower(m[3]) = 'am' and m[1]::int = 12 then 0
                else m[1]::int end) * interval '1 hour'
          + coalesce(m[2], '0')::int * interval '1 minute')::time end
  from (select regexp_match(h, '(\d{1,2})(?::(\d{2}))?\s*(am|pm)', 'i') as m) x
$$;

create or replace function public.set_start_time() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.start_time is null then new.start_time := public.parse_start_time(new.hours); end if;
  return new;
end;
$$;
drop trigger if exists set_start_time on public.shifts;
create trigger set_start_time before insert on public.shifts
  for each row execute function public.set_start_time();

update public.shifts set start_time = public.parse_start_time(hours) where start_time is null;

-- The moment the induction opens: 24 hours before the first shift starts (UK time)
create or replace function public.induction_release(p_date date, p_time time) returns timestamptz
language sql immutable set search_path = '' as $$
  select ((p_date + coalesce(p_time, time '07:00')) at time zone 'Europe/London') - interval '24 hours'
$$;

---------------------------------------------------------------- The private details

create table if not exists public.shift_site_info (
  shift_id uuid primary key references public.shifts (id) on delete cascade,
  contact_name text not null check (char_length(contact_name) between 2 and 80),
  contact_phone text not null check (contact_phone ~ '^[+0-9 ()-]{10,20}$'),
  induction_type text not null check (induction_type in ('link', 'qr', 'pdf', 'none')),
  induction_url text check (induction_url ~* '^https?://[^ ]+\.[^ ]+$' and char_length(induction_url) <= 500),
  file_path text,
  instructions text check (char_length(instructions) <= 1000),
  updated_at timestamptz not null default now(),
  check ((induction_type = 'link') = (induction_url is not null)),
  check ((induction_type in ('qr', 'pdf')) = (file_path is not null))
);
alter table public.shift_site_info enable row level security;
revoke all on public.shift_site_info from anon, authenticated;

-- Who has said they did the induction, and who confirmed it
create table if not exists public.booking_inductions (
  booking_id uuid primary key references public.bookings (id) on delete cascade,
  worker_done_at timestamptz,
  confirmed_at timestamptz,
  confirmed_by uuid references public.profiles (id) on delete set null
);
alter table public.booking_inductions enable row level security;
revoke all on public.booking_inductions from anon, authenticated;

-- Cancelled or removed: the "done" mark goes with the place, so booking again starts fresh
create or replace function public.clear_induction() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status <> 'booked' then delete from public.booking_inductions where booking_id = new.id; end if;
  return null;
end;
$$;
drop trigger if exists clear_induction on public.bookings;
create trigger clear_induction after update of status on public.bookings
  for each row when (old.status = 'booked' and new.status <> 'booked')
  execute function public.clear_induction();

---------------------------------------------------------------- The private place for the file

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('inductions', 'inductions', false, 10485760,
        array['application/pdf', 'image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

-- Files live at <shift id>/induction.<pdf|jpg|png|webp>
-- A worker may open one only while booked, and only once it has been released
create or replace function public.can_open_induction(p_path text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.shift_site_info i
    join public.shifts s on s.id = i.shift_id
    where i.file_path = p_path
      and (
        s.agency_id = public.my_agency()
        or exists (select 1 from public.bookings b
                   where b.shift_id = s.id and b.worker_id = auth.uid() and b.status = 'booked'
                     and s.cancelled_at is null
                     and now() >= public.induction_release(s.start_date, s.start_time))
      )
  );
$$;

create or replace function public.my_shift_file(p_path text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.shifts s
                 where s.id::text = split_part(p_path, '/', 1) and s.agency_id = public.my_agency());
$$;

drop policy if exists "SiteUnion add induction file" on storage.objects;
create policy "SiteUnion add induction file" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'inductions'
    and name ~ '^[0-9a-f-]{36}/induction\.(pdf|jpg|png|webp)$'
    and (select public.my_shift_file(name))
  );
drop policy if exists "SiteUnion replace induction file" on storage.objects;
create policy "SiteUnion replace induction file" on storage.objects
  for update to authenticated using (bucket_id = 'inductions' and (select public.my_shift_file(name)))
  with check (bucket_id = 'inductions' and (select public.my_shift_file(name)));
drop policy if exists "SiteUnion open induction file" on storage.objects;
create policy "SiteUnion open induction file" on storage.objects
  for select to authenticated using (
    bucket_id = 'inductions'
    and ((select public.my_shift_file(name)) or (select public.can_open_induction(name)))
  );

---------------------------------------------------------------- The agency's side

-- Saves the contact and induction for one of the agency's own shifts
create or replace function public.save_site_info(
  p_shift uuid, p_contact_name text, p_contact_phone text, p_type text,
  p_url text, p_file_path text, p_instructions text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  a uuid := public.my_agency();
  name_ text := trim(coalesce(p_contact_name, ''));
  phone_ text := trim(coalesce(p_contact_phone, ''));
  url_ text := nullif(trim(coalesce(p_url, '')), '');
begin
  if a is null then raise exception 'Only approved agencies can do this.'; end if;
  if not exists (select 1 from public.shifts where id = p_shift and agency_id = a) then
    raise exception 'Shift not found.'; end if;
  if char_length(name_) < 2 then raise exception 'Add the name of the site contact.'; end if;
  if phone_ !~ '^[+0-9 ()-]{10,20}$' or char_length(regexp_replace(phone_, '\D', '', 'g')) < 10 then
    raise exception 'Add a phone number for the site contact.'; end if;
  if p_type not in ('link', 'qr', 'pdf', 'none') then raise exception 'Choose the type of site induction.'; end if;
  if p_type = 'link' and (url_ is null or url_ !~* '^https?://[^ ]+\.[^ ]+$') then
    raise exception 'Add a working induction link, starting with https://'; end if;
  if p_type in ('qr', 'pdf') then
    if p_file_path is null or p_file_path !~ ('^' || p_shift::text || '/induction\.(pdf|jpg|png|webp)$') then
      raise exception 'Add the induction file.'; end if;
    if (p_type = 'pdf') <> (p_file_path ~ '\.pdf$') then raise exception 'The file does not match the induction type.'; end if;
    if not exists (select 1 from storage.objects where bucket_id = 'inductions' and name = p_file_path) then
      raise exception 'The file did not upload.'; end if;
  end if;
  insert into public.shift_site_info
    (shift_id, contact_name, contact_phone, induction_type, induction_url, file_path, instructions, updated_at)
  values (p_shift, left(name_, 80), phone_, p_type,
          case when p_type = 'link' then url_ end,
          case when p_type in ('qr', 'pdf') then p_file_path end,
          nullif(left(trim(coalesce(p_instructions, '')), 1000), ''), now())
  on conflict (shift_id) do update set contact_name = excluded.contact_name,
    contact_phone = excluded.contact_phone, induction_type = excluded.induction_type,
    induction_url = excluded.induction_url, file_path = excluded.file_path,
    instructions = excluded.instructions, updated_at = now();
end;
$$;

-- Which booked workers have done their induction (for the agency's own shifts only)
create or replace function public.agency_inductions()
returns table (booking_id uuid, induction_type text, status text)
language sql stable security definer set search_path = '' as $$
  select b.id, i.induction_type,
    case when i.induction_type = 'none' then 'none'
         when bi.confirmed_at is not null then 'done'
         when bi.worker_done_at is not null then 'waiting'
         when now() >= public.induction_release(s.start_date, s.start_time) then 'open'
         else 'soon' end
  from public.bookings b
  join public.shifts s on s.id = b.shift_id and s.agency_id = public.my_agency()
  join public.shift_site_info i on i.shift_id = s.id
  left join public.booking_inductions bi on bi.booking_id = b.id
  where b.status = 'booked' and s.cancelled_at is null;
$$;

create or replace function public.confirm_induction(p_booking uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.booking_inductions bi set confirmed_at = now(), confirmed_by = auth.uid()
  from public.bookings b join public.shifts s on s.id = b.shift_id
  where bi.booking_id = p_booking and b.id = p_booking and b.status = 'booked'
    and s.agency_id = public.my_agency() and bi.worker_done_at is not null;
  if not found then raise exception 'Nothing to confirm yet.'; end if;
end;
$$;

---------------------------------------------------------------- The worker's side

-- One call for everything on My Shifts. Nothing private is returned for a cancelled or removed
-- place. The contact, the instructions, the link and the file come back only once unlocked
-- (24 hours before the start). Before that the worker only learns WHEN it unlocks.
create or replace function public.my_site_info()
returns table (booking_id uuid, unlocked boolean, release_at timestamptz, induction_type text,
               status text, contact_name text, contact_phone text, instructions text, induction_url text)
language sql stable security definer set search_path = '' as $$
  with x as (
    select b.id as bid, i.*, bi.worker_done_at, bi.confirmed_at,
           public.induction_release(s.start_date, s.start_time) as rel,
           now() >= public.induction_release(s.start_date, s.start_time) as open_now
    from public.bookings b
    join public.shifts s on s.id = b.shift_id
    left join public.shift_site_info i on i.shift_id = s.id
    left join public.booking_inductions bi on bi.booking_id = b.id
    where b.worker_id = auth.uid() and b.status = 'booked' and s.cancelled_at is null
  )
  select bid, open_now, rel, induction_type,
    case when induction_type is null or induction_type = 'none' then null
         when not open_now then 'soon'
         when confirmed_at is not null then 'done'
         when worker_done_at is not null then 'waiting'
         else 'open' end,
    case when open_now then contact_name end,
    case when open_now then contact_phone end,
    case when open_now then instructions end,
    case when open_now and induction_type = 'link' then induction_url end
  from x;
$$;

-- The stored file's path, for the worker to open. Checked again by the storage rules.
create or replace function public.open_induction(p_booking uuid) returns text
language plpgsql stable security definer set search_path = '' as $$
declare r record;
begin
  select i.induction_type, i.induction_url, i.file_path into r
  from public.bookings b join public.shifts s on s.id = b.shift_id
  join public.shift_site_info i on i.shift_id = s.id
  where b.id = p_booking and b.worker_id = auth.uid() and b.status = 'booked' and s.cancelled_at is null
    and now() >= public.induction_release(s.start_date, s.start_time);
  if not found then raise exception 'The induction is not available.'; end if;
  return case r.induction_type when 'link' then r.induction_url else r.file_path end;
end;
$$;

create or replace function public.mark_induction_done(p_booking uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (
    select 1 from public.bookings b join public.shifts s on s.id = b.shift_id
    join public.shift_site_info i on i.shift_id = s.id
    where b.id = p_booking and b.worker_id = auth.uid() and b.status = 'booked'
      and s.cancelled_at is null and i.induction_type <> 'none'
      and now() >= public.induction_release(s.start_date, s.start_time)
  ) then raise exception 'The induction is not available.'; end if;
  insert into public.booking_inductions (booking_id, worker_done_at) values (p_booking, now())
  on conflict (booking_id) do nothing;
end;
$$;

---------------------------------------------------------------- The release alert

-- Every 15 minutes: anyone who booked before the unlock gets one notification when it unlocks
create or replace function public.queue_induction_alerts() returns integer
language plpgsql security definer set search_path = '' as $$
declare r record; n integer := 0;
begin
  for r in
    with due as (
      insert into public.shift_reminders (booking_id, kind)
      select b.id, 'induction'
      from public.bookings b
      join public.shifts s on s.id = b.shift_id and s.cancelled_at is null
      join public.shift_site_info i on i.shift_id = s.id
      where b.status = 'booked' and b.attendance is null
        and public.induction_release(s.start_date, s.start_time) <= now()
        and (s.start_date + coalesce(s.start_time, time '07:00')) at time zone 'Europe/London' > now()
        and b.booked_at < public.induction_release(s.start_date, s.start_time)
      on conflict do nothing
      returning booking_id
    )
    select b.worker_id, s.id as shift_id, s.role, s.location, i.induction_type
    from due d join public.bookings b on b.id = d.booking_id join public.shifts s on s.id = b.shift_id
    join public.shift_site_info i on i.shift_id = s.id
  loop
    perform public.queue_alert(r.worker_id, 'Your site details are unlocked',
      r.role || ' in ' || r.location || '. '
        || case when r.induction_type = 'none' then 'Tap to see your site contact.'
                else 'Tap to see your site contact and complete your induction.' end,
      'shift:' || r.shift_id);
    n := n + 1;
  end loop;
  return n;
end;
$$;

---------------------------------------------------------------- Who may call what

revoke execute on function
  public.save_site_info(uuid, text, text, text, text, text, text), public.agency_inductions(),
  public.confirm_induction(uuid), public.my_site_info(), public.open_induction(uuid),
  public.mark_induction_done(uuid), public.can_open_induction(text), public.my_shift_file(text)
  from public, anon;
grant execute on function
  public.save_site_info(uuid, text, text, text, text, text, text), public.agency_inductions(),
  public.confirm_induction(uuid), public.my_site_info(), public.open_induction(uuid),
  public.mark_induction_done(uuid), public.can_open_induction(text), public.my_shift_file(text)
  to authenticated;
revoke execute on function public.queue_induction_alerts() from public, anon, authenticated;
revoke execute on function public.clear_induction() from public, anon, authenticated;

select cron.schedule('induction-alerts', '*/15 * * * *', 'select public.queue_induction_alerts()');

commit;
