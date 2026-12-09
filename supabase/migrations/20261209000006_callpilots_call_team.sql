-- =====================================================================
-- Call Pilots: Assign Interviews shows the calls the Coordinator Portal put under a team (2026-12-09)
--
-- The Coordinator's Paste & Import saves the team of a call (HYD, Pradeep Anna...) in interviews.call_team
-- and leaves the Tool Drive empty until someone is picked. Call Pilots only knew a team's call by a
-- "HYD Team" placeholder in the Tool Drive, so those calls were not in the team's list.
-- cp_day_calls now also gives the call's team (callTeam); the page shows a call with no Tool Drive under
-- that team. Otherwise unchanged (same rows, same admin-only check).
-- Run after 20261209000001_coordinator.sql (it adds call_team). Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.cp_day_calls(p_date date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare sup boolean := public.cp_is_super(); teams text[] := public.cp_my_teams();
begin
  perform public.cp_require(true);
  return (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'time', to_char(i.interview_time, 'HH24:MI'),
            'candidate', cd.name, 'client', cl.name, 'role', i.role, 'round', i.round, 'status', i.interview_status,
            'toolDrive', i.tool_drive, 'toolDriveMemberId', i.tool_drive_member_id, 'duration', i.duration_minutes,
            'notes', i.notes, 'location', nullif(btrim(cd.location), ''), 'type', i.interview_type,
            'callTeam', nullif(btrim(i.call_team), ''),
            'rescheduleRequested', i.cp_reschedule_requested_at is not null) order by i.sort_key), '[]'::jsonb)
            from interviews i join candidates cd on cd.id = i.candidate_id join clients cl on cl.id = i.client_id
            left join team_members tm on tm.id = i.tool_drive_member_id
           where i.interview_date = p_date and i.interview_status <> 'Rescheduled'
             and (sup or i.tool_drive_member_id is null or tm.call_pilot_team = any(teams)
                  or (tm.call_pilot_team is not null and not public.cp_is_cp_team(tm.call_pilot_team))));
end $$;

-- let the API see the change straight away
notify pgrst, 'reload schema';
select 'Assign Interviews shows the Coordinator''s team calls' as result;
