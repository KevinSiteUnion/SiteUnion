-- SiteUnion: a no-show now takes off 15 points instead of 20.
-- Run once in Supabase: SQL Editor > New query > paste > Run.
-- Everyone's score updates straight away, including past no-shows.

create or replace function public.reliability(p_worker uuid, out score int, out completed int,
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
      no_shows := no_shows + 1; score := greatest(score - 15, 0);
    elsif r.emergency is null or r.emergency = 'declined' then
      late_cancels := late_cancels + 1; score := greatest(score - 10, 0);
    end if;
  end loop;
  -- 3 or more emergency claims in 90 days gets flagged for a closer look
  select count(*) >= 3 into flagged from public.attendance_records
  where worker_id = p_worker and emergency is not null and created_at > now() - interval '90 days';
end;
$$;
