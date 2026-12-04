-- =====================================================================
-- Call Pilots: Past calls (List / Calendar) on the Calls page.
-- cp_past_calls(p_member, p_month) returns every past call of one month
-- (before today's list day): Completed, Cancelled, Date Pending and not
-- updated (still Scheduled, group 'notUpdated' as in cp_my_calls). Rows
-- replaced by a reschedule ('Rescheduled')
-- are left out, as on the rest of the Calls page.
-- Who sees what is the same as cp_my_calls:
--   admin, no member   -> every call of the admin's teams (super admin: all)
--   admin + member     -> that handler's calls, if the handler is in scope
--   handler            -> calls where they are Tool Drive or Call Support
-- Safe to run more than once.
-- =====================================================================

create or replace function public.cp_past_calls(p_member bigint default null, p_month date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  today date := public.cp_list_today();
  m_from date; m_to date;
  me bigint; adm boolean := public.cp_is_admin(); sup boolean := public.cp_is_super(); teams text[] := public.cp_my_teams();
  all_calls boolean;
begin
  perform public.cp_require();
  m_from := date_trunc('month', coalesce(p_month, today))::date;
  m_to := least((m_from + interval '1 month' - interval '1 day')::date, today - 1);
  all_calls := adm and p_member is null;
  me := case when adm and p_member is not null and public.cp_member_in_scope(p_member) then p_member
             when adm then null else public.cp_member_id() end;
  if (not all_calls and me is null) or m_from > today - 1 then
    return jsonb_build_object('today', today, 'from', m_from, 'to', m_to, 'memberId', me, 'all', all_calls, 'calls', '[]'::jsonb);
  end if;
  return jsonb_build_object('today', today, 'from', m_from, 'to', m_to, 'memberId', me, 'all', all_calls, 'calls', (
    select coalesce(jsonb_agg(r order by r->>'date', r->>'sort'), '[]'::jsonb) from (
      select jsonb_build_object(
        'id', i.id, 'date', i.interview_date, 'time', to_char(i.interview_time, 'HH24:MI'), 'sort', i.sort_key,
        'candidate', cd.name, 'client', cl.name, 'role', i.role, 'round', i.round, 'type', i.interview_type,
        'duration', i.duration_minutes, 'status', i.interview_status, 'notes', i.notes, 'feedback', i.feedback,
        'myPart', case when all_calls then 'All' when i.tool_drive_member_id = me then 'Tool Drive' else 'Call Support' end,
        'toolDrive', i.tool_drive, 'toolDriveMemberId', i.tool_drive_member_id, 'team', td.call_pilot_team,
        'support', nullif(concat_ws(', ', s1.name, s2.name), ''), 'support1', i.call_support_1, 'support2', i.call_support_2,
        'rescheduleRequested', i.cp_reschedule_requested_at is not null, 'rescheduleNote', i.cp_reschedule_note,
        'group', case when i.interview_status = 'Scheduled' then 'notUpdated' else 'done' end) r
        from interviews i
        join candidates cd on cd.id = i.candidate_id
        join clients cl on cl.id = i.client_id
        left join team_members td on td.id = i.tool_drive_member_id
        left join team_members s1 on s1.id = i.call_support_1
        left join team_members s2 on s2.id = i.call_support_2
       where i.interview_date between m_from and m_to
         and i.interview_status <> 'Rescheduled'
         and (case when all_calls then
                sup or i.tool_drive_member_id is null or td.call_pilot_team = any(teams)
                    or td.call_pilot_team is null or not public.cp_is_cp_team(td.call_pilot_team)
              else i.tool_drive_member_id = me or i.call_support_1 = me or i.call_support_2 = me end)) z));
end $$;

do $g$
begin
  revoke all on function public.cp_past_calls(bigint, date) from public, anon;
  grant execute on function public.cp_past_calls(bigint, date) to authenticated;
end $g$;

-- let the API see the new function straight away
notify pgrst, 'reload schema';
