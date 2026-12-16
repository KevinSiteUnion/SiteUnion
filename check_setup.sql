-- SiteUnion setup check. Only READS, changes nothing. Safe to run any time.
-- Every row should say YES. A NO means that SQL file still needs running.
select item, case when ok then 'YES' else 'NO - run ' || file end as result
from (values
  ('Chat',                       'chat.sql',          to_regprocedure('public.send_chat(uuid,text)') is not null or exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='send_chat')),
  ('Chat attachments',           'chat_files.sql',    exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='send_chat_file')),
  ('Voice calls',                'chat_calls.sql',    exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='start_call')),
  ('Right-to-work photos',       'rtw_photos.sql',    exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='open_rtw_photo')),
  ('Delete / cancel shifts',     'shifts_manage.sql', exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='delete_shift')),
  ('Plans and shift fills',      'fill_credits.sql',  exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='agency_fill_state')),
  ('Agency checks and team code','agency_checks.sql', exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='my_team_code')),
  ('Date of birth',              'worker_dob.sql',    exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='set_my_dob'))
) as t(item, file, ok);
