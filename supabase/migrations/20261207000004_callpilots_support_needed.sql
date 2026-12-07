-- =====================================================================
-- Call Pilots · Assign Interviews: "Support needed" (2026-12-07)
-- When nobody of the team is free at a call's time, an admin can mark the call "Support needed".
-- The Tool Drive becomes "<Team> Team · Support needed" (no person, so no Tool Drive incentive),
-- and the call stays in the team's "to assign" list until someone is picked.
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================
create or replace function public.cp_support_needed(p_date date, p_ids bigint[], p_team text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  t text := public.cp_clean(p_team); lbl text; i interviews%rowtype; res text;
  out jsonb := '[]'::jsonb; n_set int := 0; n_bad int := 0;
begin
  perform public.cp_require(true);
  if t is null or not public.cp_is_cp_team(t) then raise exception 'Choose the team'; end if;
  if not public.cp_is_super() and not (t = any(public.cp_my_teams())) then
    raise exception 'You can only change calls of your own Call Pilots team' using errcode = '42501';
  end if;
  lbl := t || ' Team · Support needed';
  for i in select * from interviews where id = any(coalesce(p_ids, '{}')) order by id for update loop
    if i.interview_date is distinct from p_date then res := 'other_day';
    elsif i.tool_drive_member_id is not null and not public.cp_member_assignable(i.tool_drive_member_id) then res := 'other_team';
    elsif i.tool_drive_member_id is null and i.tool_drive = lbl then res := 'unchanged';
    else
      update interviews set tool_drive = lbl, tool_drive_member_id = null where id = i.id;
      res := 'support_needed';
    end if;
    if res = 'support_needed' then n_set := n_set + 1; elsif res <> 'unchanged' then n_bad := n_bad + 1; end if;
    out := out || jsonb_build_array(jsonb_build_object('interviewId', i.id, 'result', res, 'previous', i.tool_drive));
  end loop;
  if n_set > 0 then
    insert into activity_log (actor_email, action, entity)
    values (public.cp_email(), format('Call Pilots %s: %s call(s) marked %s', p_date, n_set, lbl), 'interviews');
  end if;
  return jsonb_build_object('set', n_set, 'notApplied', n_bad, 'rows', out);
end $$;
revoke all on function public.cp_support_needed(date, bigint[], text) from public, anon;
grant execute on function public.cp_support_needed(date, bigint[], text) to authenticated;

notify pgrst, 'reload schema';
select 'cp_support_needed ready' as result;
