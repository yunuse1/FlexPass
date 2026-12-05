-- Newer Supabase projects no longer auto-grant public-schema objects to service_role.
-- The Edge Functions (login, admin-members, password-*) use the service_role client, so grant it explicitly.
-- service_role is server-side only and bypasses RLS; anon/authenticated privileges are unchanged.
grant usage on schema public to service_role;
grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;
grant execute on all functions in schema public to service_role;
alter default privileges in schema public grant all on tables to service_role;
alter default privileges in schema public grant all on sequences to service_role;
alter default privileges in schema public grant execute on functions to service_role;
