-- =====================================================================
-- Turn off the Coverage Desk and Google Doc syncs (2026-12-11)
--
-- Calls now come in through Coordinator > Interviews > Paste & Import only. The syncs added second copies
-- of the same calls, so their code was removed from the portal, and their schedules stop here:
--   ttop-coverage-sync  (every 30 minutes)
--   ttop-doc-sync-6am / ttop-doc-sync-6pm
-- Nothing is deleted: the old sync history (sync_runs, doc_sync_lines, coverage_sync_links) stays as it is.
-- The Interview Inbox and phone alert schedules keep running.
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job
     where jobname in ('ttop-coverage-sync', 'ttop-doc-sync-6am', 'ttop-doc-sync-6pm');
  end if;
end $$;

select 'Coverage Desk and Google Doc syncs turned off' as result;
