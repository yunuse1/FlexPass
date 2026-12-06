-- Security review fix: revoke external execution rights on the trigger function.
-- Trigger functions cannot be called through RPC; this removes unnecessary permission.
revoke all on function public.set_updated_at() from public, anon, authenticated;
