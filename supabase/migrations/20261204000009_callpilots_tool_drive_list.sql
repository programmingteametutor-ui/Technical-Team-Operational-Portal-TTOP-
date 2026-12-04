-- =====================================================================
-- Call Pilots: Tool Drive list tab on Add Interviews (2026-12-04)
--
-- Paste the day's Tool Drive list (team headings like *HYD Team*, "Name (UK) - 6:30 (*Karthikeya*)").
-- Preview shows every call of the day with the Tool Drive it will get; Save applies it.
--   * a line with a (*Name*) tag  -> that person is the Tool Drive
--   * a line with no tag           -> the team heading itself ("HYD Team"), so the call shows on that
--                                     team's Assign Interviews; a call that already has a person keeps it
--   cp_list_calls             : every call of a list day (admins), for the preview
--   cp_apply_tool_drive_list  : apply the matched lines (p_dry = true only checks)
-- Admins change only their own teams' calls and people (super admin: all). People of other teams
-- (Development and other "Other" Tool Drives) can be set by any admin, as in TTOP.
-- Run after 20261204000008. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

-- "HYD Team" / "Pradeep Anna team" -> the Call Pilots team it names (else null)
create or replace function public.cp_placeholder_team(p text) returns text
language sql immutable as $$
  select t from unnest(array['HYD', 'Pradeep Anna']) t
   where lower(btrim(regexp_replace(coalesce(p, ''), '\s*team\s*$', '', 'i'))) = lower(t) limit 1 $$;

create or replace function public.cp_list_calls(p_date date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.cp_require(true);
  return (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'time', to_char(i.interview_time, 'HH24:MI'),
            'candidate', cd.name, 'client', cl.name, 'role', i.role, 'round', i.round, 'type', i.interview_type,
            'status', i.interview_status, 'duration', i.duration_minutes, 'notes', i.notes,
            'toolDrive', i.tool_drive, 'toolDriveMemberId', i.tool_drive_member_id, 'team', tm.call_pilot_team) order by i.sort_key), '[]'::jsonb)
            from interviews i join candidates cd on cd.id = i.candidate_id join clients cl on cl.id = i.client_id
            left join team_members tm on tm.id = i.tool_drive_member_id
           where i.interview_date = p_date and i.interview_status <> 'Rescheduled');
end $$;

create or replace function public.cp_apply_tool_drive_list(p_date date, p_rows jsonb, p_dry boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb; out jsonb := '[]'::jsonb; res text; i interviews%rowtype; mid bigint; mname text; mteam text; ct text; pt text; v_team text;
  sup boolean := public.cp_is_super(); teams text[] := public.cp_my_teams(); n_set int := 0; n_same int := 0; n_bad int := 0;
  mine boolean;
begin
  perform public.cp_require(true);
  if jsonb_typeof(p_rows) <> 'array' then raise exception 'p_rows must be a JSON array'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    res := null; mid := null; mname := null; mteam := null; ct := null; pt := null;
    v_team := public.cp_clean(r->>'team');
    select * into i from interviews where id = nullif(r->>'interviewId', '')::bigint for update;
    if not found then res := 'not_found';
    elsif i.interview_date is distinct from p_date then res := 'other_day';
    elsif i.interview_status = 'Rescheduled' then res := 'rescheduled';
    else
      -- whose call is it now? (a person of a Call Pilots team, or that team's placeholder)
      select call_pilot_team into ct from team_members where id = i.tool_drive_member_id;
      if ct is null and i.tool_drive_member_id is null then ct := public.cp_placeholder_team(i.tool_drive); end if;
      mine := sup or ct is null or not public.cp_is_cp_team(ct) or ct = any(teams);
      if not mine then res := 'other_team';
      elsif nullif(r->>'memberId', '') is not null then
        mid := (r->>'memberId')::bigint;
        select name, call_pilot_team into mname, mteam from team_members where id = mid;
        if mname is null then res := 'unknown_person';
        elsif mteam is not null and public.cp_is_cp_team(mteam) and not (sup or mteam = any(teams)) then res := 'person_in_other_team';
        elsif i.tool_drive_member_id = mid then res := 'unchanged';
        else
          if not p_dry then update interviews set tool_drive = mname, tool_drive_member_id = mid where id = i.id; end if;
          res := case when i.tool_drive_member_id is null and coalesce(btrim(i.tool_drive), '') = '' then 'assigned' else 'changed' end;
        end if;
      elsif v_team is not null then
        pt := public.cp_placeholder_team(v_team); mname := v_team;
        if pt is not null and not (sup or pt = any(teams)) then res := 'other_team';
        elsif i.tool_drive_member_id is not null then res := 'kept_existing';      -- a person already drives it
        elsif lower(coalesce(btrim(i.tool_drive), '')) = lower(v_team) then res := 'unchanged';
        else
          if not p_dry then update interviews set tool_drive = v_team, tool_drive_member_id = null where id = i.id; end if;
          res := case when coalesce(btrim(i.tool_drive), '') = '' then 'assigned' else 'changed' end;
        end if;
      else res := 'no_tool_drive';
      end if;
    end if;
    if res in ('assigned', 'changed') then n_set := n_set + 1;
    elsif res in ('unchanged', 'kept_existing') then n_same := n_same + 1;
    else n_bad := n_bad + 1; end if;
    out := out || jsonb_build_array(jsonb_build_object('interviewId', i.id, 'result', res, 'name', mname, 'previous', i.tool_drive));
  end loop;
  if not p_dry and n_set > 0 then
    insert into activity_log (actor_email, action, entity)
    values (public.cp_email(), format('Call Pilots Tool Drive list %s: %s set, %s unchanged, %s not applied', p_date, n_set, n_same, n_bad), 'interviews');
  end if;
  return jsonb_build_object('dry', p_dry, 'set', n_set, 'unchanged', n_same, 'notApplied', n_bad, 'rows', out);
end $$;

do $g$
begin
  revoke all on function public.cp_placeholder_team(text), public.cp_list_calls(date), public.cp_apply_tool_drive_list(date, jsonb, boolean) from public, anon;
  grant execute on function public.cp_placeholder_team(text), public.cp_list_calls(date), public.cp_apply_tool_drive_list(date, jsonb, boolean) to authenticated;
end $g$;

-- let the API see the new functions straight away
notify pgrst, 'reload schema';
