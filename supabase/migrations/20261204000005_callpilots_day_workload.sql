-- =====================================================================
-- Call Pilots: Handler Workload for one list day (Calls page, Today and
-- Past calls). Per handler, the calls where they are the Tool Drive:
--   assigned    every call of the day (all statuses)
--   scheduled   Scheduled / Date Pending (not updated yet)
--   completed, cancelled, rescheduled (replaced by a new date)
--   night       calls from 2:00 to 5:59 AM (the Auto assign night rule)
-- Who is listed (same scope as cp_my_calls):
--   admin, no member -> every Call Pilots handler of the admin's teams
--                       (super admin: both teams), also with 0 calls
--   admin + member   -> that handler, if in scope
--   handler          -> only themselves
-- Safe to run more than once.
-- =====================================================================

create or replace function public.cp_day_workload(p_date date, p_member bigint default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  adm boolean := public.cp_is_admin(); sup boolean := public.cp_is_super(); teams text[] := public.cp_my_teams();
  me bigint; all_rows boolean;
begin
  perform public.cp_require();
  all_rows := adm and p_member is null;
  me := case when adm and p_member is not null and public.cp_member_in_scope(p_member) then p_member
             when adm then null else public.cp_member_id() end;
  if (not all_rows and me is null) or p_date is null then
    return jsonb_build_object('date', p_date, 'rows', '[]'::jsonb);
  end if;
  return jsonb_build_object('date', p_date, 'rows', (
    select coalesce(jsonb_agg(jsonb_build_object(
             'memberId', tm.id, 'name', tm.name, 'team', tm.call_pilot_team,
             'assigned', coalesce(w.assigned, 0), 'scheduled', coalesce(w.scheduled, 0),
             'completed', coalesce(w.completed, 0), 'cancelled', coalesce(w.cancelled, 0),
             'rescheduled', coalesce(w.rescheduled, 0), 'night', coalesce(w.night, 0))
           order by tm.call_pilot_team, tm.name), '[]'::jsonb)
      from team_members tm
      left join lateral (
        select count(*) as assigned,
               count(*) filter (where i.interview_status in ('Scheduled', 'Date Pending')) as scheduled,
               count(*) filter (where i.interview_status = 'Completed') as completed,
               count(*) filter (where i.interview_status = 'Cancelled') as cancelled,
               count(*) filter (where i.interview_status = 'Rescheduled') as rescheduled,
               count(*) filter (where i.interview_time >= time '02:00' and i.interview_time < time '06:00') as night
          from interviews i
         where i.interview_date = p_date and i.tool_drive_member_id = tm.id) w on true
     where case when all_rows
                then tm.is_call_pilot and public.cp_is_cp_team(tm.call_pilot_team) and (sup or tm.call_pilot_team = any(teams))
                else tm.id = me end));
end $$;

do $g$
begin
  revoke all on function public.cp_day_workload(date, bigint) from public, anon;
  grant execute on function public.cp_day_workload(date, bigint) to authenticated;
end $g$;

-- let the API see the new function straight away
notify pgrst, 'reload schema';
