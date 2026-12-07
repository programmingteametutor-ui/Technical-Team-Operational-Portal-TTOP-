-- =====================================================================
-- TTOP sign-in: "canceling statement due to statement timeout" (2026-12-07)
--
-- When a user (not an admin) signs in, TTOP loads the other POCs' interviews from the view
-- interview_records_all. For EVERY interview the view called is_approved() and owns_candidate(),
-- and owns_candidate() looked up the user's team member again (profiles + team_members by email).
-- With thousands of interviews, read in pages of 1,000, each page did that work for all of them,
-- took 7-8 seconds and some hit the statement timeout, so signing in failed.
--
-- Now "is the user approved" and "which team member is the user" are worked out once per request.
-- Same columns, same rows, same rule (an interview is "mine" when I am the candidate's Technical POC).
-- The portal also no longer fails to sign in if this list cannot be loaded.
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

drop view if exists public.interview_records_all;
create view public.interview_records_all with (security_invoker = false) as
  with me as materialized (select public.is_approved() as ok, public.my_member_id() as mid)
  select i.id, c.name as candidate, i.role, cl.name as client, i.interview_date, i.interview_time,
         i.duration_minutes, i.round, tm.name as technical_poc, i.interview_type,
         i.interview_status, i.sort_key, coalesce(c.technical_poc_id = me.mid, false) as is_mine, i.prep_status,
         i.tool_drive, i.sheet_date, i.is_technical, i.marked_technical_by
    from me
    cross join public.interviews i
    join public.candidates c on c.id = i.candidate_id
    join public.clients cl on cl.id = i.client_id
    left join public.team_members tm on tm.id = c.technical_poc_id
   where me.ok;
revoke all on public.interview_records_all from anon;
grant select on public.interview_records_all to authenticated;

-- the list is read newest first
create index if not exists interviews_sort_key_idx on public.interviews (sort_key desc);
create index if not exists candidates_technical_poc_idx on public.candidates (technical_poc_id);

notify pgrst, 'reload schema';
