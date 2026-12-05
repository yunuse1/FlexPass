-- INITIAL ADMINISTRATOR SETUP (one-time step, not a migration)
--
-- First, in Supabase Dashboard: Authentication -> Users -> Add user -> Create new user
--   Email: <username>@members.flexpass (for example, yagiz@members.flexpass)
--   Password: a strong password
--   Check "Auto Confirm User"
--
-- Then replace the two values below in SQL Editor and run the script.

insert into public.profiles (id, username, full_name, role)
select id, 'REPLACE_WITH_USERNAME', 'REPLACE WITH FULL NAME', 'admin'
from auth.users
where email = 'REPLACE_WITH_USERNAME@members.flexpass';
