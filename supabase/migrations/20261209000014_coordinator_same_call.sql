-- =====================================================================
-- Coordinator Portal: the day's list updates the calls already in TTOP (2026-12-12)
--
-- The TTOP Google Doc sync is back (Round 2 and above, and technical 1st rounds of 60 minutes). When the
-- Coordinator saves a day in Interviews > Paste & Import:
--   * a call already in TTOP for the same candidate, client and round on that day is UPDATED to the list's
--     time (before, a different time added a second interview);
--   * the other Scheduled calls of that day are moved to Date Pending in TTOP (co_keep_list_day, flag off_list)
--     and are no longer shown in the Coordinator's Date Pending list or its alerts;
--   * a call moved off a list that a later list names again gets its date back and loses the off_list flag.
-- Run after 20261209000013_coordinator_td_list.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.co_save_interviews(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; i int := 0; out jsonb := '[]'::jsonb; cid bigint; clid bigint; rd text; dt date; tm time; st text; tdid bigint; tdn text;
  ex interviews%rowtype; newid bigint; chk jsonb; fl text[]; act text; bf boolean; own boolean;
begin
  perform public.co_require();
  -- Backfilled rounds first (lowest round first), so the live call meets its history
  for r in select e from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) with ordinality as z(e, o)
            order by coalesce((z.e ->> 'backfilled')::boolean, false) desc,
                     case when z.e ->> 'round' = 'Final' then 99 else coalesce(substring(z.e ->> 'round' from '[0-9]+')::int, 0) end, z.o loop
    i := i + 1;
    begin
      cid := nullif(r ->> 'candidate_id', '')::bigint;
      fl := array(select jsonb_array_elements_text(coalesce(r -> 'flags', '[]'::jsonb)));
      if cid is null and r ? 'new_candidate' then
        chk := public.co_check_candidate(r -> 'new_candidate' ->> 'name', r -> 'new_candidate' ->> 'location');
        -- the exact record already exists (same name and country, or the very same name): use it
        cid := coalesce((chk -> 'exact' -> 0 ->> 'id')::bigint,
                        (select coalesce(x.merged_into, x.id) from candidates x
                          where public.name_key(x.name) = public.name_key(r -> 'new_candidate' ->> 'name') limit 1));
        if cid is null then
          insert into candidates (name, location, technical_poc_id, active)
          values (btrim(regexp_replace(r -> 'new_candidate' ->> 'name', '\s+', ' ', 'g')), nullif(btrim(r -> 'new_candidate' ->> 'location'), ''),
                  nullif(r -> 'new_candidate' ->> 'technical_poc_id', '')::bigint, true)
          returning id into cid;
          if not ('record_not_listed' = any(fl)) then fl := array_append(fl, 'record_not_listed'::text); end if;
        end if;
      end if;
      if cid is null or not exists (select 1 from candidates where id = cid and merged_into is null) then raise exception 'Candidate not found'; end if;
      clid := coalesce(nullif(r ->> 'client_id', '')::bigint, public.co_client_id(r ->> 'client', true));
      if clid is null then raise exception 'Client is missing'; end if;
      rd := coalesce(nullif(btrim(r ->> 'round'), ''), 'Round 1');
      if rd !~ '^(Round [1-9][0-9]?|Final|Loop)$' then raise exception 'Round must be Round 1, Round 2, ... Final or Loop'; end if;
      dt := nullif(r ->> 'date', '')::date;
      tm := nullif(r ->> 'time', '')::time;
      bf := coalesce((r ->> 'backfilled')::boolean, false);
      -- an earlier round the candidate took on their own: done, but no date, time or Tool Drive is known
      own := bf and coalesce((r ->> 'own')::boolean, false);
      if own then
        dt := null; tm := null;
        if not ('candidate_own' = any(fl)) then fl := array_append(fl, 'candidate_own'::text); end if;
      end if;
      st := case when own then 'Completed' when dt is null or tm is null then 'Date Pending' when bf or dt < public.co_today() then 'Completed' else 'Scheduled' end;
      tdid := nullif(r ->> 'td_member_id', '')::bigint;
      tdn := nullif(btrim(coalesce(r ->> 'td_name', '')), '');
      if tdid is null and tdn is not null then tdid := public.cp_match_member(tdn); end if;
      if tdid is not null then tdn := (select name from team_members where id = tdid); end if;
      act := 'added'; newid := null;
      -- already recorded: the same candidate at the same date and time (whatever the client is called there:
      -- "Task Us" / "TaskUs"), or the same client and round still Date Pending
      select * into ex from interviews x where x.candidate_id = cid
         and x.interview_status not in ('Rescheduled', 'Cancelled')
         and ((st = 'Date Pending' and x.interview_status = 'Date Pending' and x.client_id = clid and x.round = rd)
           or (own and x.client_id = clid and x.round = rd)
           or (st <> 'Date Pending' and x.interview_date = dt and x.interview_time = tm))
       order by (x.client_id = clid) desc, x.id
       limit 1;
      if found then
        newid := ex.id; act := 'exists';
        -- fill in what the saved call is missing (a call from the Google Doc has no team or Tool Drive person);
        -- what is already there is kept
        if (ex.tool_drive_member_id is null and ex.tool_drive is null and (tdid is not null or tdn is not null))
           or (ex.call_team is null and nullif(r ->> 'team', '') is not null)
           or (ex.call_type is null and nullif(r ->> 'call_type', '') is not null)
           or (nullif(btrim(ex.role), '') is null and nullif(btrim(r ->> 'role'), '') is not null)
           or not (fl <@ coalesce(ex.co_flags, '{}'::text[])) then
          update interviews set
                 tool_drive = case when ex.tool_drive_member_id is null and ex.tool_drive is null then tdn else tool_drive end,
                 tool_drive_member_id = case when ex.tool_drive_member_id is null and ex.tool_drive is null then tdid else tool_drive_member_id end,
                 call_team = coalesce(call_team, nullif(r ->> 'team', '')),
                 call_type = coalesce(call_type, nullif(r ->> 'call_type', '')),
                 role = coalesce(nullif(btrim(role), ''), nullif(btrim(r ->> 'role'), '')),
                 co_flags = array(select distinct u from unnest(coalesce(co_flags, '{}'::text[]) || fl) u)
           where id = ex.id;
          act := 'filled';
        end if;
      else
        -- the same call already in TTOP on that day at another time (added from the Google Doc or by hand):
        -- updated to the list's time, never added a second time
        ex := null;
        if st <> 'Date Pending' and not own and not bf then
          select * into ex from interviews x where x.candidate_id = cid and x.client_id = clid and x.round = rd and x.interview_date = dt
             and x.interview_status in ('Scheduled', 'Completed') and not coalesce(x.backfilled, false)
           order by x.id limit 1;
        end if;
        if ex.id is not null then
          update interviews set interview_time = tm, interview_status = st,
                 duration_minutes = coalesce(nullif(r ->> 'duration', '')::int, duration_minutes),
                 tool_drive = case when tool_drive_member_id is null and tool_drive is null then tdn else tool_drive end,
                 tool_drive_member_id = case when tool_drive_member_id is null and tool_drive is null then tdid else tool_drive_member_id end,
                 call_type = coalesce(call_type, nullif(r ->> 'call_type', '')), call_team = coalesce(call_team, nullif(r ->> 'team', '')),
                 role = coalesce(nullif(btrim(role), ''), nullif(btrim(r ->> 'role'), '')),
                 co_flags = array(select distinct u from unnest(coalesce(co_flags, '{}'::text[]) || fl) u where u <> 'off_list')
           where id = ex.id;
          newid := ex.id; act := 'updated';
        else
        -- a Date Pending call of the same round gets its date and time
        select * into ex from interviews x where x.candidate_id = cid and x.client_id = clid and x.round = rd and x.interview_status = 'Date Pending' order by x.id limit 1;
        if found and st <> 'Date Pending' and not own then
          update interviews set interview_date = dt, interview_time = tm, interview_status = st,
                 tool_drive = coalesce(tdn, tool_drive), tool_drive_member_id = coalesce(tdid, tool_drive_member_id),
                 call_type = coalesce(nullif(r ->> 'call_type', ''), call_type), call_team = coalesce(nullif(r ->> 'team', ''), call_team),
                 duration_minutes = coalesce(nullif(r ->> 'duration', '')::int, duration_minutes),
                 role = coalesce(nullif(btrim(r ->> 'role'), ''), role),
                 co_flags = array(select distinct u from unnest(coalesce(co_flags, '{}'::text[]) || fl) u where u <> 'off_list')
           where id = ex.id;
          newid := ex.id; act := 'updated';
        else
          insert into interviews (candidate_id, client_id, role, interview_date, interview_time, duration_minutes, round, source,
                                  interview_status, tool_drive, tool_drive_member_id, call_type, call_team, co_flags, backfilled,
                                  notes, sheet_date, prep_status)
          values (cid, clid, nullif(btrim(r ->> 'role'), ''), dt, tm, coalesce(nullif(r ->> 'duration', '')::int, 60), rd, 'Direct',
                  st, tdn, tdid, nullif(r ->> 'call_type', ''), nullif(r ->> 'team', ''), fl, bf,
                  nullif(btrim(concat_ws(' · ', nullif(r ->> 'notes', ''), case when own then 'Taken by the candidate on their own (date not known)' end,
                                         case when bf then 'Backfilled (history only)' end)), ''),
                  public.co_today(), 'Pending')
          returning id into newid;
        end if;
        end if;
      end if;
      if nullif(r ->> 'pending_id', '') is not null then
        update co_pending set status = 'completed', interview_id = newid, candidate_id = cid, closed_at = now(), closed_by = public.co_actor()
         where id = (r ->> 'pending_id')::bigint;
      end if;
      out := out || jsonb_build_array(jsonb_build_object('key', r -> 'key', 'ok', true, 'id', newid, 'action', act, 'candidate_id', cid,
               'missing', to_jsonb(public.co_missing_rounds(cid, clid, rd))));
    exception when others then
      out := out || jsonb_build_array(jsonb_build_object('key', r -> 'key', 'ok', false, 'error', sqlerrm));
    end;
  end loop;
  if i > 0 then
    insert into activity_log (actor_email, action, entity)
    values (public.co_actor(), format('Coordinator: %s call(s) saved', (select count(*) from jsonb_array_elements(out) e where (e ->> 'ok')::boolean and e ->> 'action' <> 'exists')), 'interviews');
  end if;
  return out;
end $$;
revoke all on function public.co_save_interviews(jsonb) from public, anon;
grant execute on function public.co_save_interviews(jsonb) to authenticated;


create or replace function public.co_interviews(p_from date, p_to date, p_status text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  if p_status = 'Date Pending' then
    return coalesce((select jsonb_agg(public._co_interview_json(x) order by x.interview_date nulls first, x.id)
                       from interviews x where x.interview_status = 'Date Pending' and not ('off_list' = any(coalesce(x.co_flags, '{}'::text[])))
                        and coalesce(x.interview_date, x.created_at::date) >= public.co_start()), '[]'::jsonb);
  elsif p_status = 'Missing rounds' then
    return coalesce((select jsonb_agg(public._co_interview_json(x) || jsonb_build_object('missing', to_jsonb(public.co_missing_rounds(x.candidate_id, x.client_id, x.round)))
                       order by x.sort_key desc)
                       from interviews x
                      where x.interview_status not in ('Cancelled', 'Rescheduled') and x.round <> 'Loop' and x.round_rank > 1
                        and x.interview_date between greatest(coalesce(p_from, public.co_today() - 30), public.co_start()) and coalesce(p_to, public.co_today() + 60)
                        and cardinality(public.co_missing_rounds(x.candidate_id, x.client_id, x.round)) > 0), '[]'::jsonb);
  end if;
  return coalesce((select jsonb_agg(public._co_interview_json(x) order by x.sort_key, x.id)
                     from interviews x where x.interview_date between greatest(p_from, public.co_start()) and p_to
                      and (p_status is null or p_status = '' or x.interview_status = p_status)), '[]'::jsonb);
end $$;

create or replace function public.co_alerts() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d0 date := public.co_today(); s0 date := public.co_start();
begin
  perform public.co_require();
  return jsonb_build_object(
    'duplicates', (select count(*) from public._co_dup_pairs()),
    'pendingOld', (select count(*) from co_pending q where q.status = 'open' and q.list_date >= s0 and q.list_date < d0)
                + (select count(*) from interviews x where x.interview_status = 'Date Pending' and not ('off_list' = any(coalesce(x.co_flags, '{}'::text[]))) and coalesce(x.interview_date, x.created_at::date) between s0 and d0 - 1),
    'pendingToday', (select count(*) from co_pending q where q.status = 'open' and q.list_date >= d0),
    'missingRounds', (select count(*) from interviews x
                       where x.interview_status not in ('Cancelled', 'Rescheduled') and x.round <> 'Loop' and x.round_rank > 1
                         and x.interview_date between greatest(d0 - 30, s0) and d0 + 60
                         and cardinality(public.co_missing_rounds(x.candidate_id, x.client_id, x.round)) > 0),
    'closuresIncomplete', (select count(*) from closers k
                            where k.closer_month >= s0 and ((coalesce(btrim(k.tool_drive), '') = '' and k.tool_drive_member_id is null) or k.round_placed is null)));
end $$;

notify pgrst, 'reload schema';
select 'Coordinator: the list updates the calls already in TTOP' as result;
