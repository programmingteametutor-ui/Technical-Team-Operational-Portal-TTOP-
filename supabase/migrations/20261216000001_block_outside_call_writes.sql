-- =====================================================================
-- Calls and Tool Drives come only from our own portal (2026-12-16)
--
-- Calls and Tool Drive names were still arriving from Coverage Desk. The portal's own Coverage Desk sync was
-- removed on 2026-12-11, so these writes come from outside: a program that holds the project's service key.
--
-- From now on the database refuses to add or change a call (interviews) through the API unless:
--   * a signed-in portal user does it (TTOP, Coordinator, Call Pilots), or
--   * it is one of the portal's own server jobs (Google Doc sync, Interview Inbox). They identify themselves
--     with the header x-ttop-writer.
-- Anything else with the service key, such as Coverage Desk, gets an error and nothing is saved.
-- SQL you run here in the SQL Editor and the portal's scheduled database jobs are not affected.
--
-- The check at the bottom shows the calls written from outside the portal in the last 7 days.
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.trg_interviews_only_portal() returns trigger
language plpgsql as $$
declare
  c jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  h jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
begin
  if c is null then return new; end if;                                   -- not through the API: SQL Editor, pg_cron
  if c ->> 'role' = 'authenticated' then return new; end if;              -- a signed-in portal user
  if coalesce(h ->> 'x-ttop-writer', '') in ('doc-sync', 'interview-inbox') then return new; end if;   -- the portal's own server jobs
  raise exception 'Calls can only be added or changed in the Interview Operations Portal (refused a % write from outside the portal)',
    coalesce(c ->> 'role', 'unknown') using errcode = '42501';
end $$;
revoke all on function public.trg_interviews_only_portal() from public, anon, authenticated;

drop trigger if exists t_interviews_only_portal on public.interviews;
create trigger t_interviews_only_portal before insert or update on public.interviews
  for each row execute function public.trg_interviews_only_portal();

-- the old Coverage Desk schedule, in case it is still there
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'ttop-coverage-sync' or command ilike '%sync-coverage%';
  end if;
end $$;

notify pgrst, 'reload schema';

-- ---------- Check ----------
-- Calls added or changed in the last 7 days by something that is not a signed-in person ("system").
-- Before this file, these rows were the Coverage Desk data. After it, only the Doc sync and the Inbox should show here.
select date(at at time zone 'Asia/Kolkata') as day, action, coalesce(note, '') as note,
       count(*) as calls, count(*) filter (where changes ? 'tool_drive') as with_tool_drive
  from public.audit_log
 where entity = 'interviews' and actor = 'system' and at > now() - interval '7 days'
 group by 1, 2, 3 order by 1 desc, 4 desc;
