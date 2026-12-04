-- =====================================================================
-- Call Pilots: Handler Workload for a range of list days (Past calls,
-- List view: the whole month up to yesterday). Same counts and same
-- access rules as cp_day_workload (20261204000005); at most 62 days.
-- Safe to run more than once.
-- =====================================================================

create or replace function public.cp_range_workload(p_from date, p_to date, p_member bigint default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  adm boolean := public.cp_is_admin(); sup boolean := public.cp_is_super(); teams text[] := public.cp_my_teams();
  me bigint; all_rows boolean;
begin
  perform public.cp_require();
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 62 then
    raise exception 'Choose a range of at most 62 days';
  end if;
  all_rows := adm and p_member is null;
  me := case when adm and p_member is not null and public.cp_member_in_scope(p_member) then p_member
             when adm then null else public.cp_member_id() end;
  if not all_rows and me is null then
    return jsonb_build_object('from', p_from, 'to', p_to, 'rows', '[]'::jsonb);
  end if;
  return jsonb_build_object('from', p_from, 'to', p_to, 'rows', (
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
         where i.interview_date between p_from and p_to and i.tool_drive_member_id = tm.id) w on true
     where case when all_rows
                then tm.is_call_pilot and public.cp_is_cp_team(tm.call_pilot_team) and (sup or tm.call_pilot_team = any(teams))
                else tm.id = me end));
end $$;

do $g$
begin
  revoke all on function public.cp_range_workload(date, date, bigint) from public, anon;
  grant execute on function public.cp_range_workload(date, date, bigint) to authenticated;
end $g$;

-- let the API see the new function straight away
notify pgrst, 'reload schema';
