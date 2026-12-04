-- =====================================================================
-- Call Pilots: "Rescheduled" button on the call card (2026-12-04)
--
-- Instead of "Request reschedule", the Tool Drive (or an admin) marks the interview Rescheduled
-- straight away, like Completed / Cancelled. The note (new date / time or reason) is added to the
-- feedback. The new interview comes with the next list, as in TTOP. Everything else is unchanged.
-- Run after 20261204000007. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.cp_update_call(p_id bigint, p_action text, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  i interviews%rowtype; me bigint := public.cp_member_id(); adm boolean := public.cp_is_admin();
  who text; note text := public.cp_clean(p_note); stamp text;
begin
  perform public.cp_require();
  select * into i from interviews where id = p_id for update;
  if not found then raise exception 'Call not found'; end if;
  if adm and i.tool_drive_member_id is not null and i.tool_drive_member_id is distinct from me
     and not public.cp_member_in_scope(i.tool_drive_member_id) then
    raise exception 'This call belongs to another team' using errcode = '42501';
  end if;
  if not adm and (me is null or (i.tool_drive_member_id is distinct from me
      and not (p_action = 'feedback' and me in (i.call_support_1, i.call_support_2)))) then
    raise exception 'Not your call' using errcode = '42501';
  end if;
  who := coalesce((select name from team_members where id = me), public.cp_email());
  stamp := to_char(now() at time zone 'Asia/Kolkata', 'DD Mon HH24:MI');

  if p_action = 'complete' then
    if i.interview_status not in ('Scheduled') then raise exception 'Only a scheduled call can be completed'; end if;
    if i.interview_date > public.cp_list_today() then raise exception 'This call is in the future'; end if;
    update interviews set interview_status = 'Completed', cp_reschedule_requested_at = null, cp_reschedule_note = null,
           feedback = case when note is null then feedback else concat_ws(E'\n', feedback, '[' || stamp || ' ' || who || '] ' || note) end
     where id = p_id;
  elsif p_action = 'cancel' then
    if i.interview_status not in ('Scheduled','Date Pending') then raise exception 'Only a scheduled call can be cancelled'; end if;
    update interviews set interview_status = 'Cancelled', cp_reschedule_requested_at = null, cp_reschedule_note = null,
           feedback = case when note is null then feedback else concat_ws(E'\n', feedback, '[' || stamp || ' ' || who || '] Cancelled: ' || note) end
     where id = p_id;
  elsif p_action = 'reschedule' then
    if i.interview_status not in ('Scheduled','Date Pending') then raise exception 'Only a scheduled call can be rescheduled'; end if;
    update interviews set interview_status = 'Rescheduled', cp_reschedule_requested_at = null, cp_reschedule_note = null,
           feedback = case when note is null then feedback else concat_ws(E'\n', feedback, '[' || stamp || ' ' || who || '] Rescheduled: ' || note) end
     where id = p_id;
  elsif p_action = 'request_reschedule' then
    if i.interview_status not in ('Scheduled','Date Pending') then raise exception 'Only a scheduled call can be rescheduled'; end if;
    update interviews set cp_reschedule_requested_at = now(), cp_reschedule_note = note where id = p_id;
  elsif p_action = 'clear_reschedule' then
    if not adm then raise exception 'Admins only' using errcode = '42501'; end if;
    update interviews set cp_reschedule_requested_at = null, cp_reschedule_note = null where id = p_id;
  elsif p_action = 'feedback' then
    if note is null then raise exception 'Write the feedback first'; end if;
    update interviews set feedback = concat_ws(E'\n', feedback, '[' || stamp || ' ' || who || '] ' || note) where id = p_id;
  else
    raise exception 'Unknown action %', p_action;
  end if;

  insert into activity_log (actor_email, action, entity, entity_id)
  values (public.cp_email(), 'Call Pilots: ' || replace(p_action, '_', ' ') || coalesce(' - ' || left(note, 200), ''), 'interview', p_id::text);
  return jsonb_build_object('ok', true, 'id', p_id, 'action', p_action);
end $$;

do $g$
begin
  revoke all on function public.cp_update_call(bigint, text, text) from public, anon;
  grant execute on function public.cp_update_call(bigint, text, text) to authenticated;
end $g$;

-- let the API see the change straight away
notify pgrst, 'reload schema';
