-- SiteUnion: "Health and safety risks" and "Expenses" can be left empty when a shift or offer has none.
-- Run this once in the Supabase SQL Editor. It is safe to run twice.
-- Until it is run, leaving them empty will say "Couldn't publish the shift".

begin;

-- Drop the old "must not be empty" rules on those two boxes (shifts and offers)
do $$
declare r record;
begin
  for r in
    select c.conrelid::regclass::text as tbl, c.conname
    from pg_constraint c
    join pg_attribute a on a.attrelid = c.conrelid and a.attnum = any (c.conkey)
    where c.contype = 'c' and array_length(c.conkey, 1) = 1
      and c.conrelid in ('public.shifts'::regclass, 'public.proposals'::regclass)
      and a.attname in ('safety_risks', 'expenses')
  loop
    execute format('alter table %s drop constraint %I', r.tbl, r.conname);
  end loop;
end $$;

-- Keep the upper limits, allow empty
alter table public.shifts add constraint shifts_safety_risks_len check (char_length(safety_risks) <= 1000);
alter table public.shifts add constraint shifts_expenses_len check (char_length(expenses) <= 500);
alter table public.proposals add constraint proposals_safety_risks_len check (char_length(safety_risks) <= 1000);
alter table public.proposals add constraint proposals_expenses_len check (char_length(expenses) <= 500);

commit;
