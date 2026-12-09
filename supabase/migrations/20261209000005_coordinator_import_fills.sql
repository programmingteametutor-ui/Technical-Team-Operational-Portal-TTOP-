-- =====================================================================
-- Coordinator Portal: Paste & Import fills in calls that are already saved (2026-12-09)
--
-- A call already on record (from the Google Doc sync or an earlier import) used to be left as it was:
-- no team, no Tool Drive person. Now, when the import has the same candidate at the same date and time:
--   * the saved call gets the Tool Drive person, team, call type, role and flags it is missing
--     (what is already filled in is kept; the incentive follows the Tool Drive person as usual);
--   * the client may be written another way ("Task Us" / "TaskUs", "Ebay" / "eBay Inc.") and it is still
--     the same call, not a second one.
-- Run after 20261209000004_coordinator_recruiter_poc.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.co_save_interviews(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; i int := 0; out jsonb := '[]'::jsonb; cid bigint; clid bigint; rd text; dt date; tm time; st text; tdid bigint; tdn text;
  ex interviews%rowtype; newid bigint; chk jsonb; fl text[]; act text; bf boolean;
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
      st := case when dt is null or tm is null then 'Date Pending' when bf or dt < public.co_today() then 'Completed' else 'Scheduled' end;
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
        -- a Date Pending call of the same round gets its date and time
        select * into ex from interviews x where x.candidate_id = cid and x.client_id = clid and x.round = rd and x.interview_status = 'Date Pending' limit 1;
        if found and st <> 'Date Pending' then
          update interviews set interview_date = dt, interview_time = tm, interview_status = st,
                 tool_drive = coalesce(tdn, tool_drive), tool_drive_member_id = coalesce(tdid, tool_drive_member_id),
                 call_type = coalesce(nullif(r ->> 'call_type', ''), call_type), call_team = coalesce(nullif(r ->> 'team', ''), call_team),
                 duration_minutes = coalesce(nullif(r ->> 'duration', '')::int, duration_minutes),
                 role = coalesce(nullif(btrim(r ->> 'role'), ''), role), co_flags = array(select distinct u from unnest(co_flags || fl) u)
           where id = ex.id;
          newid := ex.id; act := 'updated';
        else
          insert into interviews (candidate_id, client_id, role, interview_date, interview_time, duration_minutes, round, source,
                                  interview_status, tool_drive, tool_drive_member_id, call_type, call_team, co_flags, backfilled,
                                  notes, sheet_date, prep_status)
          values (cid, clid, nullif(btrim(r ->> 'role'), ''), dt, tm, coalesce(nullif(r ->> 'duration', '')::int, 60), rd, 'Direct',
                  st, tdn, tdid, nullif(r ->> 'call_type', ''), nullif(r ->> 'team', ''), fl, bf,
                  nullif(btrim(concat_ws(' · ', nullif(r ->> 'notes', ''), case when bf then 'Backfilled (history only)' end)), ''),
                  public.co_today(), 'Pending')
          returning id into newid;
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

notify pgrst, 'reload schema';
select 'Import fills in saved calls' as result;
