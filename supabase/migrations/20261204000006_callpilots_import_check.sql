-- =====================================================================
-- Call Pilots: "Check this import" on the call cards (2026-12-04)
--
-- Same check as the TTOP interview card (interviews.import_check): a new candidate or client
-- added with the name only, a role, or the same round already in the portal. Everyone sees it
-- with the suggested names ("Did you mean ..."); admins and the call's Tool Drive can answer it.
-- An answer here is the same answer in TTOP (same column).
--   * cp_my_calls       : each call also has 'check' and 'dupeOf'
--   * cp_import_suggest : names close to the new candidate / client (the page picks the best 3)
--   * cp_import_fix     : Use <candidate> / Use <client> / Use <role> / reschedule / Looks right
-- Run after 20261204000005. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

-- a check with only 'src' / 'by' left is nothing to check
create or replace function public.cp_check_tidy(k jsonb) returns jsonb
language sql immutable as $$
  select case when k is null or (k - 'src' - 'by') = '{}'::jsonb then null else k end $$;

-- may the caller see this call? (admins: calls of their teams; handlers: their own calls)
create or replace function public.cp_call_visible(p_id bigint, p_edit boolean default false) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from interviews i left join team_members td on td.id = i.tool_drive_member_id
    where i.id = p_id and (
      (public.cp_is_admin() and (public.cp_is_super() or i.tool_drive_member_id is null or td.call_pilot_team = any(public.cp_my_teams())
                                 or td.call_pilot_team is null or not public.cp_is_cp_team(td.call_pilot_team)))
      or i.tool_drive_member_id = public.cp_member_id()
      or (not p_edit and (i.call_support_1 = public.cp_member_id() or i.call_support_2 = public.cp_member_id())))) $$;

-- Calls page: same as 20261126000005, plus the import check
create or replace function public.cp_my_calls(p_member bigint default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  today date := public.cp_list_today();
  me bigint; adm boolean := public.cp_is_admin(); sup boolean := public.cp_is_super(); teams text[] := public.cp_my_teams();
  all_calls boolean;
begin
  perform public.cp_require();
  all_calls := adm and p_member is null;
  me := case when adm and p_member is not null and public.cp_member_in_scope(p_member) then p_member
             when adm then null else public.cp_member_id() end;
  if not all_calls and me is null then
    return jsonb_build_object('today', today, 'memberId', null, 'all', false, 'calls', '[]'::jsonb);
  end if;
  return jsonb_build_object('today', today, 'memberId', me, 'all', all_calls, 'calls', (
    select coalesce(jsonb_agg(r order by r->>'date', r->>'sort'), '[]'::jsonb) from (
      select jsonb_build_object(
        'id', i.id, 'date', i.interview_date, 'time', to_char(i.interview_time, 'HH24:MI'), 'sort', i.sort_key,
        'candidate', cd.name, 'client', cl.name, 'role', i.role, 'round', i.round, 'type', i.interview_type,
        'duration', i.duration_minutes, 'status', i.interview_status, 'notes', i.notes, 'feedback', i.feedback,
        'myPart', case when all_calls then 'All' when i.tool_drive_member_id = me then 'Tool Drive' else 'Call Support' end,
        'toolDrive', i.tool_drive, 'toolDriveMemberId', i.tool_drive_member_id, 'team', td.call_pilot_team,
        'support', nullif(concat_ws(', ', s1.name, s2.name), ''), 'support1', i.call_support_1, 'support2', i.call_support_2,
        'rescheduleRequested', i.cp_reschedule_requested_at is not null, 'rescheduleNote', i.cp_reschedule_note,
        'check', public.cp_check_tidy(i.import_check) - 'by',
        'dupeOf', case when dx.id is not null and dx.id <> i.id then jsonb_build_object('id', dx.id, 'date', dx.interview_date,
                    'time', to_char(dx.interview_time, 'HH24:MI'), 'status', dx.interview_status) end,
        'group', case
          when i.interview_date = today then 'today'
          when i.interview_date = today + 1 then 'tomorrow'
          when i.interview_date > today + 1 and i.interview_date <= today + 6 then 'week'
          when i.interview_date < today and i.interview_status = 'Scheduled' then 'notUpdated'
          else 'other' end) r
        from interviews i
        join candidates cd on cd.id = i.candidate_id
        join clients cl on cl.id = i.client_id
        left join team_members td on td.id = i.tool_drive_member_id
        left join team_members s1 on s1.id = i.call_support_1
        left join team_members s2 on s2.id = i.call_support_2
        left join interviews dx on dx.id = case when coalesce(i.import_check->>'dupe', '') ~ '^\d+$' then (i.import_check->>'dupe')::bigint end
       where i.interview_date between today - 30 and today + 6
         and i.interview_status <> 'Rescheduled'
         and (i.interview_date >= today or i.interview_status = 'Scheduled')
         and (case when all_calls then
                sup or i.tool_drive_member_id is null or td.call_pilot_team = any(teams)
                    or td.call_pilot_team is null or not public.cp_is_cp_team(td.call_pilot_team)
              else i.tool_drive_member_id = me or i.call_support_1 = me or i.call_support_2 = me end)) z));
end $$;

-- Names close to the new candidate / client of these calls (same first letters of a word / of the
-- client key). The page scores them like TTOP and shows the best 3.
create or replace function public.cp_import_suggest(p_ids bigint[])
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare out jsonb := '{}'::jsonb; i record; cands jsonb; cls jsonb; ck text;
begin
  perform public.cp_require();
  for i in select x.id, x.candidate_id, x.client_id, x.import_check k, cd.name cand, cl.name client
             from interviews x join candidates cd on cd.id = x.candidate_id join clients cl on cl.id = x.client_id
            where x.id = any(coalesce(p_ids, '{}')) and x.import_check is not null limit 200 loop
    if not public.cp_call_visible(i.id) then continue; end if;
    cands := '[]'::jsonb; cls := '[]'::jsonb;
    if (i.k ? 'newCandidate') then
      select coalesce(jsonb_agg(n), '[]'::jsonb) into cands from (
        select c.name n from candidates c
         where c.id <> i.candidate_id and public.name_key(c.name) <> public.name_key(i.cand)
           and exists (select 1 from regexp_split_to_table(public.name_key(c.name), ' ') a, regexp_split_to_table(public.name_key(i.cand), ' ') b
                        where length(a) >= 2 and length(b) >= 2 and left(a, 3) = left(b, 3))
         order by c.name limit 60) z;
    end if;
    if (i.k ? 'newClient') then
      ck := public.client_key(i.client);
      if ck <> '' then
        select coalesce(jsonb_agg(n), '[]'::jsonb) into cls from (
          select c.name n from clients c
           where c.id <> i.client_id and public.client_key(c.name) <> ''
             and left(public.client_key(c.name), least(3, length(ck), length(public.client_key(c.name)))) = left(ck, least(3, length(ck), length(public.client_key(c.name))))
           order by c.name limit 60) z;
      end if;
    end if;
    out := out || jsonb_build_object(i.id::text, jsonb_build_object('cands', cands, 'clients', cls));
  end loop;
  return out;
end $$;

-- Answer the check. Admins (calls of their teams) and the call's Tool Drive.
--   cand  : p_value = existing candidate name -> every interview of the new candidate moves to it
--   client: p_value = existing client name    -> this call (and other new-client calls of that name) use it
--   role  : the suggested role from the check
--   resched: the earlier interview of the same round becomes Rescheduled
--   ok    : p_value = one part ('dupe', 'role', ...) or empty = the whole check ("Looks right")
create or replace function public.cp_import_fix(p_id bigint, p_action text, p_value text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare i interviews%rowtype; tid bigint; tname text; n int := 0; other interviews%rowtype; msg text;
begin
  perform public.cp_require();
  select * into i from interviews where id = p_id;
  if not found then raise exception 'This call is no longer in the portal'; end if;
  if not public.cp_call_visible(p_id, true) then raise exception 'Only an admin or the Tool Drive of this call can do this' using errcode = '42501'; end if;
  if i.import_check is null then return jsonb_build_object('ok', true, 'message', 'Already checked'); end if;

  if p_action = 'cand' then
    select id, name into tid, tname from candidates
     where public.name_key(name) = public.name_key(p_value) and id <> i.candidate_id order by id limit 1;
    if tid is null then raise exception 'Candidate % not found', p_value; end if;
    update interviews set candidate_id = tid,
           import_check = public.cp_check_tidy(import_check - 'newCandidate')
     where candidate_id = i.candidate_id;
    get diagnostics n = row_count;
    begin
      delete from candidates c where c.id = i.candidate_id and not exists (select 1 from interviews x where x.candidate_id = c.id);
    exception when others then null;   -- still used elsewhere: keep it
    end;
    msg := format('candidate -> %s (%s interviews)', tname, n);
  elsif p_action = 'client' then
    select id, name into tid, tname from clients
     where lower(name) = lower(p_value) and id <> i.client_id order by id limit 1;
    if tid is null then raise exception 'Client % not found', p_value; end if;
    update interviews set client_id = tid,
           import_check = public.cp_check_tidy(import_check - 'newClient')
     where client_id = i.client_id and (id = p_id or import_check ? 'newClient');
    get diagnostics n = row_count;
    begin
      delete from clients c where c.id = i.client_id and not exists (select 1 from interviews x where x.client_id = c.id);
    exception when others then null;
    end;
    msg := format('client -> %s (%s interviews)', tname, n);
  elsif p_action = 'role' then
    tname := public.cp_clean(i.import_check->>'role');
    if tname is null then raise exception 'No role to use'; end if;
    update interviews set role = tname, import_check = public.cp_check_tidy(import_check - 'role' - 'newRole') where id = p_id;
    msg := 'role -> ' || tname;
  elsif p_action = 'resched' then
    select * into other from interviews
     where id = case when coalesce(i.import_check->>'dupe', '') ~ '^\d+$' then (i.import_check->>'dupe')::bigint end and id <> p_id;
    if not found then raise exception 'The other interview is no longer in the portal'; end if;
    if other.interview_status not in ('Scheduled', 'Date Pending', 'Completed') then
      raise exception 'The other interview is %, so it cannot be rescheduled', other.interview_status;
    end if;
    update interviews set interview_status = 'Rescheduled' where id = other.id;
    update interviews set rescheduled_from = other.id, import_check = public.cp_check_tidy(import_check - 'dupe') where id = p_id;
    msg := 'reschedule of interview ' || other.id;
  elsif p_action = 'ok' then
    if coalesce(p_value, '') = '' then
      update interviews set import_check = null where id = p_id;
      msg := 'looks right';
    else
      update interviews set import_check = public.cp_check_tidy(import_check - p_value - case when p_value = 'role' then 'newRole' else '' end) where id = p_id;
      msg := 'ok: ' || p_value;
    end if;
  else
    raise exception 'Unknown action %', p_action;
  end if;

  insert into activity_log (actor_email, action, entity, entity_id)
  values (public.cp_email(), 'Call Pilots import check: ' || msg, 'interviews', p_id::text);
  return jsonb_build_object('ok', true, 'message', msg);
end $$;

do $g$
begin
  revoke all on function public.cp_check_tidy(jsonb), public.cp_call_visible(bigint, boolean), public.cp_my_calls(bigint),
    public.cp_import_suggest(bigint[]), public.cp_import_fix(bigint, text, text) from public, anon;
  grant execute on function public.cp_check_tidy(jsonb), public.cp_call_visible(bigint, boolean), public.cp_my_calls(bigint),
    public.cp_import_suggest(bigint[]), public.cp_import_fix(bigint, text, text) to authenticated;
end $g$;

-- let the API see the new functions straight away
notify pgrst, 'reload schema';
