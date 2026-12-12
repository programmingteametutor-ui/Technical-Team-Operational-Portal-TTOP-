-- =====================================================================
-- TTOP Google Doc sync back on: 6:00 AM and 6:00 PM IST (2026-12-12)
--
-- The sync brings into TTOP only Round 2 and above, and 1st rounds that are technical and 60 minutes or longer.
-- It never adds a duplicate: a candidate is only matched (never created), and a call already in TTOP is updated
-- instead of added again. Days the Coordinator saved in Paste & Import are left to the Coordinator's list.
--
-- The portal address and CRON_SECRET are read from a schedule you already have (the old doc sync, the phone
-- alerts or the Interview Inbox), so no secret is typed here. If none is found, fill the two lines marked ⬇.
-- Run after 20261209000014_coordinator_same_call.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- To stop it later: select cron.unschedule('ttop-doc-sync-6am'); select cron.unschedule('ttop-doc-sync-6pm');
-- =====================================================================
create extension if not exists pg_cron;
create extension if not exists pg_net;

do $$
declare
  -- ⬇ only if no schedule is found: your portal address, e.g. https://your-portal.vercel.app
  site   text := 'https://YOUR-APP.vercel.app';
  -- ⬇ only if no schedule is found: the same text as CRON_SECRET in Vercel (never save it in GitHub)
  secret text := 'YOUR_CRON_SECRET';
  old text; cmd text; app_url text;
begin
  if site like '%YOUR-APP%' or secret = 'YOUR_CRON_SECRET' then
    select command into old from cron.job
     where command ~ 'https?://[^'']+/api/' and command ~ 'Bearer '
     order by (jobname like 'ttop-doc-sync%') desc, jobid
     limit 1;
    if old is null then raise exception 'No schedule found to copy the address and secret from. Fill in the two lines marked ⬇'; end if;
    site   := substring(old from '(https?://[^/'']+)/api/');
    secret := substring(old from 'Bearer ([^''"]+)[''"]');
    if site is null or secret is null then
      raise exception 'Could not read the address / secret from the existing schedule. Fill in the two lines marked ⬇';
    end if;
  end if;
  app_url := site || '/api/sync-doc';
  cmd := format($c$select net.http_get(url := %L, headers := jsonb_build_object('Authorization', %L), timeout_milliseconds := 120000)$c$,
                app_url, 'Bearer ' || secret);
  perform cron.unschedule(jobname) from cron.job where jobname in ('ttop-doc-sync-6am', 'ttop-doc-sync-6pm');
  perform cron.schedule('ttop-doc-sync-6am', '30 0 * * *', cmd);   -- 00:30 UTC = 6:00 AM IST
  perform cron.schedule('ttop-doc-sync-6pm', '30 12 * * *', cmd);  -- 12:30 UTC = 6:00 PM IST
  execute cmd;                                                      -- one sync right now
  raise notice 'Doc sync scheduled at 6 AM and 6 PM IST: %', app_url;
end $$;

-- You should see 2 rows, both active = true
select jobname, schedule, active from cron.job where jobname like 'ttop-doc-sync%';
