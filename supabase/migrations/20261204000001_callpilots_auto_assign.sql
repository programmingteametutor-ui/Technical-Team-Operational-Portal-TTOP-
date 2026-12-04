-- =====================================================================
-- Call Pilots: Auto assign on Assign Interviews (2026-12-04)
--
-- The day's calls now include their notes, so Auto assign can see a person asked for
-- in the list ("strictly Pradeep Anna", "only Naresh", "handler: ..."). Nothing else changes.
-- Run after 20261130000001. Safe to run again.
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
            'notes', i.notes,
            'rescheduleRequested', i.cp_reschedule_requested_at is not null) order by i.sort_key), '[]'::jsonb)
            from interviews i join candidates cd on cd.id = i.candidate_id join clients cl on cl.id = i.client_id
            left join team_members tm on tm.id = i.tool_drive_member_id
           where i.interview_date = p_date and i.interview_status <> 'Rescheduled'
             and (sup or i.tool_drive_member_id is null or tm.call_pilot_team = any(teams)
                  or (tm.call_pilot_team is not null and not public.cp_is_cp_team(tm.call_pilot_team))));
end $$;

do $g$
begin
  revoke all on function public.cp_day_calls(date) from public, anon;
  grant execute on function public.cp_day_calls(date) to authenticated;
end $g$;

-- let the API see the change straight away
notify pgrst, 'reload schema';
