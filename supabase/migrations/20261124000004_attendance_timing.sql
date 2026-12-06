-- Generate no-show penalties every ten minutes with pg_cron.
-- If the extension is unavailable, the system still runs process_no_shows() when pages open.
create extension if not exists pg_cron with schema pg_catalog;

select cron.schedule('process-no-shows', '*/10 * * * *', 'select public.process_no_shows()');
