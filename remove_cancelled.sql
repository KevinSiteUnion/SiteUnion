-- SiteUnion: workers can remove cancelled shifts from their own list.
-- This only hides the card. The booking record, and the Reliability Score, are not touched.
alter table public.bookings add column if not exists hidden_at timestamptz;

create or replace function public.hide_booking(p_booking uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.bookings set hidden_at = now()
  where id = p_booking and worker_id = (select auth.uid()) and status <> 'booked';
  if not found then raise exception 'You can only remove a cancelled shift.'; end if;
end;
$$;

revoke all on function public.hide_booking(uuid) from public, anon;
grant execute on function public.hide_booking(uuid) to authenticated;
