-- =====================================================================
-- TTOP: the other POCs' calls list also gives the normal feedback (2026-12-22)
--
-- So a card shows any feedback the call has: the normal feedback (Call Pilots) and the technical feedback.
-- Run after 20261222000003_technical_feedback.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace view public.interview_records_all with (security_invoker = false) as
  with me as materialized (select public.is_approved() as ok, public.my_member_id() as mid)
  select i.id, c.name as candidate, i.role, cl.name as client, i.interview_date, i.interview_time,
         i.duration_minutes, i.round, tm.name as technical_poc, i.interview_type,
         i.interview_status, i.sort_key, coalesce(c.technical_poc_id = me.mid, false) as is_mine, i.prep_status,
         i.tool_drive, i.sheet_date, i.is_technical, i.marked_technical_by,
         i.tool_drive_member_id, i.technical_feedback, i.feedback
    from me
    cross join public.interviews i
    join public.candidates c on c.id = i.candidate_id
    join public.clients cl on cl.id = i.client_id
    left join public.team_members tm on tm.id = c.technical_poc_id
   where me.ok;
revoke all on public.interview_records_all from anon;
grant select on public.interview_records_all to authenticated;

notify pgrst, 'reload schema';
select 'Feedback on every card ready' as result;
