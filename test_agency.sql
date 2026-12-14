-- Turns the test user into an approved agency.
-- First create test-agency@example.com under Authentication > Users.
update public.profiles
set full_name = 'Test Agency', account_type = 'agency', approved = true
where id = (select id from auth.users where email = 'test-agency@example.com');
