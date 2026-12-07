-- =====================================================================
-- Coverage Desk -> TTOP sync: run it every 30 minutes (2026-12-07).
-- Run this AFTER the CD_DB_* settings are in Vercel and the preview on TTOP's Auto Sync page looks right.
-- Uses the portal address and CRON_SECRET already saved in the doc sync schedule.
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- To stop it later: select cron.unschedule('ttop-coverage-sync');
-- =====================================================================
create extension if not exists pg_cron;
create extension if not exists pg_net;

do $$
declare
  -- ⬇ only needed if the doc auto-sync is not set up: portal address + /api/sync-coverage
  app_url text := 'https://YOUR-APP.vercel.app/api/sync-coverage';
  -- ⬇ only needed if the doc auto-sync is not set up: same text as CRON_SECRET in Vercel
  secret  text := 'YOUR_CRON_SECRET';
  old text; cmd text;
begin
  if app_url like '%YOUR-APP%' or secret = 'YOUR_CRON_SECRET' then
    select command into old from cron.job where jobname = 'ttop-doc-sync-6am';
    if old is null then raise exception 'The doc sync schedule is not set up. Fill in the two lines marked ⬇'; end if;
    app_url := regexp_replace(substring(old from 'url := ''([^'']+)'''), '/api/sync-doc.*$', '/api/sync-coverage');
    secret  := substring(old from 'Bearer ([^'']+)''');
    if app_url is null or secret is null then
      raise exception 'Could not read the address / secret from the doc sync schedule. Fill in the two lines marked ⬇';
    end if;
  end if;
  cmd := format($c$select net.http_get(url := %L, headers := jsonb_build_object('Authorization', %L), timeout_milliseconds := 120000)$c$,
                app_url, 'Bearer ' || secret);
  perform cron.unschedule(jobname) from cron.job where jobname = 'ttop-coverage-sync';
  perform cron.schedule('ttop-coverage-sync', '*/30 * * * *', cmd);
  execute cmd;                                   -- one sync right now
  raise notice 'Scheduled every 30 minutes: %', app_url;
end $$;

-- You should see 1 row, active = true
select jobname, schedule, active from cron.job where jobname = 'ttop-coverage-sync';
