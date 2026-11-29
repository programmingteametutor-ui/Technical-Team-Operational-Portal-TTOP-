-- =====================================================================
-- Call Pilots: fixed call details and roles from the list (2026-11-29)
--
--   * Edit call: nobody (admins included) changes the date, time, duration, round or type in
--     Call Pilots; they come from the interview list (change them in TTOP if they are wrong).
--   * Add Interviews: a role that is not used on any interview yet is left empty and the
--     interview is still added; the preview shows "Role left empty: <role>" and the interview's
--     notes keep "Role in list: <role>".
-- Run after 20261126000006. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.cp_edit_call(p_id bigint, p_fields jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  i interviews%rowtype; f jsonb := coalesce(p_fields, '{}'::jsonb);
  me bigint := public.cp_member_id(); adm boolean := public.cp_is_admin();
  types text[] := array['Recruiter','Technical','Hiring Manager','Leadership','Director','Coding',
                        'System Design','Assessment','Presentation','Cultural Fit','Onsite'];
  v_date date; v_time time; v_dur int; v_round text; v_type text; v_role text; v_status text; v_notes text; v_fb text;
  v_cand bigint; v_client bigint; v_td bigint; v_tdname text; v_s1 bigint; v_s2 bigint; nm text;
  changed text[] := '{}';
begin
  perform public.cp_require();
  if jsonb_typeof(f) <> 'object' then raise exception 'p_fields must be a JSON object'; end if;
  select * into i from interviews where id = p_id for update;
  if not found then raise exception 'Call not found'; end if;
  if adm then
    if not public.cp_call_in_admin_scope(i.tool_drive_member_id) then
      raise exception 'This call belongs to another team' using errcode = '42501';
    end if;
  elsif me is null or i.tool_drive_member_id is distinct from me then
    raise exception 'Only the Tool Drive of this call (or an admin) can edit it' using errcode = '42501';
  end if;
  if not adm and (f ? 'candidate' or f ? 'client' or f ? 'toolDriveMemberId' or f ? 'support1' or f ? 'support2') then
    raise exception 'Only an admin can change the candidate, client, Tool Drive or Call Support' using errcode = '42501';
  end if;
  if f ? 'date' or f ? 'time' or f ? 'duration' or f ? 'round' or f ? 'type' then
    raise exception 'Date, time, duration, round and type are fixed from the interview list (change them in TTOP)' using errcode = '42501';
  end if;

  v_date   := case when f ? 'date' then nullif(f->>'date', '')::date else i.interview_date end;
  v_time   := case when f ? 'time' then nullif(f->>'time', '')::time else i.interview_time end;
  v_dur    := case when f ? 'duration' then nullif(regexp_replace(coalesce(f->>'duration', ''), '\D', '', 'g'), '')::int else i.duration_minutes end;
  v_round  := case when f ? 'round' then public.cp_clean(f->>'round') else i.round end;
  v_type   := case when f ? 'type' then public.cp_clean(f->>'type') else i.interview_type end;
  v_role   := case when f ? 'role' then public.cp_clean(f->>'role') else i.role end;
  v_status := case when f ? 'status' then public.cp_clean(f->>'status') else i.interview_status end;
  v_notes  := case when f ? 'notes' then public.cp_clean(f->>'notes') else i.notes end;
  v_fb     := case when f ? 'feedback' then nullif(btrim(coalesce(f->>'feedback', '')), '') else i.feedback end;
  v_cand   := i.candidate_id; v_client := i.client_id; v_td := i.tool_drive_member_id; v_tdname := i.tool_drive;
  v_s1     := case when f ? 'support1' then nullif(f->>'support1', '')::bigint else i.call_support_1 end;
  v_s2     := case when f ? 'support2' then nullif(f->>'support2', '')::bigint else i.call_support_2 end;

  if v_round is null or v_round !~ '^(Round [1-9][0-9]?|Final|Loop)$' then raise exception 'Round must be Round 1, Round 2 ... Final or Loop'; end if;
  if v_type is null or not (v_type = any(types)) then raise exception 'Unknown interview type %', coalesce(v_type, ''); end if;
  if v_dur is null or v_dur < 5 or v_dur > 600 then raise exception 'Duration must be between 5 and 600 minutes'; end if;
  if v_status is distinct from i.interview_status and v_status not in ('Scheduled','Completed','Cancelled','Date Pending') then
    raise exception 'Status must be Scheduled, Completed, Cancelled or Date Pending';
  end if;
  if (v_date is null or v_time is null) and v_status not in ('Date Pending','Cancelled','Rescheduled') then
    raise exception 'Give the date and time, or set the status to Date Pending';
  end if;
  if not adm and v_status = 'Completed' and v_status is distinct from i.interview_status
     and (v_date is null or v_date > public.cp_list_today()) then
    raise exception 'A call in the future cannot be marked Completed';
  end if;

  if adm and f ? 'candidate' then
    nm := public.cp_clean(f->>'candidate');
    if nm is null then raise exception 'Candidate name is missing'; end if;
    select id into v_cand from candidates where public.name_key(name) = public.name_key(nm) order by id limit 1;
    if v_cand is null then
      insert into candidates (name) values (nm) returning id into v_cand;
      changed := changed || ('new candidate ' || nm);
    end if;
  end if;
  if adm and f ? 'client' then
    nm := public.cp_clean(f->>'client');
    if nm is null then raise exception 'Client name is missing'; end if;
    select id into v_client from clients
     where lower(name) = lower(nm) or (public.client_key(name) <> '' and public.client_key(name) = public.client_key(nm))
     order by (lower(name) = lower(nm)) desc, id limit 1;
    if v_client is null then
      insert into clients (name) values (nm) returning id into v_client;
      changed := changed || ('new client ' || nm);
    end if;
  end if;
  if adm and f ? 'toolDriveMemberId' then
    v_td := nullif(f->>'toolDriveMemberId', '')::bigint;
    if v_td is null then v_tdname := null;
    else
      if not public.cp_is_super() and not public.cp_member_assignable(v_td) then
        raise exception 'This person is in the other Call Pilots team' using errcode = '42501';
      end if;
      select name into v_tdname from team_members where id = v_td;
      if v_tdname is null then raise exception 'Tool Drive person not found'; end if;
    end if;
  end if;
  if v_s1 is not null and v_s1 = v_s2 then raise exception 'Call Support 1 and 2 must be different people'; end if;
  if (v_s1 is not null and not exists (select 1 from team_members where id = v_s1))
     or (v_s2 is not null and not exists (select 1 from team_members where id = v_s2)) then
    raise exception 'Call Support person not found';
  end if;

  if v_cand is distinct from i.candidate_id then changed := changed || 'candidate'::text; end if;
  if v_client is distinct from i.client_id then changed := changed || 'client'::text; end if;
  if v_role is distinct from i.role then changed := changed || 'role'::text; end if;
  if v_date is distinct from i.interview_date then changed := changed || 'date'::text; end if;
  if v_time is distinct from i.interview_time then changed := changed || 'time'::text; end if;
  if v_dur is distinct from i.duration_minutes then changed := changed || 'duration'::text; end if;
  if v_round is distinct from i.round then changed := changed || 'round'::text; end if;
  if v_type is distinct from i.interview_type then changed := changed || 'type'::text; end if;
  if v_status is distinct from i.interview_status then changed := changed || ('status ' || v_status); end if;
  if v_td is distinct from i.tool_drive_member_id then changed := changed || 'Tool Drive'::text; end if;
  if v_s1 is distinct from i.call_support_1 or v_s2 is distinct from i.call_support_2 then changed := changed || 'Call Support'::text; end if;
  if v_notes is distinct from i.notes then changed := changed || 'notes'::text; end if;
  if v_fb is distinct from i.feedback then changed := changed || 'feedback'::text; end if;
  if cardinality(changed) = 0 then return jsonb_build_object('ok', true, 'id', p_id, 'changed', '[]'::jsonb); end if;

  begin
    update interviews set
      candidate_id = v_cand, client_id = v_client, role = v_role,
      interview_date = v_date, interview_time = v_time, duration_minutes = v_dur,
      round = v_round, interview_type = v_type, interview_status = v_status,
      tool_drive_member_id = v_td, tool_drive = v_tdname, call_support_1 = v_s1, call_support_2 = v_s2,
      notes = v_notes, feedback = v_fb,
      -- a new date/time or a final status answers a reschedule request
      cp_reschedule_requested_at = case when v_date is distinct from i.interview_date or v_time is distinct from i.interview_time
                                          or v_status in ('Completed','Cancelled') then null else cp_reschedule_requested_at end,
      cp_reschedule_note = case when v_date is distinct from i.interview_date or v_time is distinct from i.interview_time
                                  or v_status in ('Completed','Cancelled') then null else cp_reschedule_note end
     where id = p_id;
  exception when unique_violation then
    raise exception 'The same interview (candidate, client, round, date and time) is already in the portal';
  end;

  insert into activity_log (actor_email, action, entity, entity_id)
  values (public.cp_email(), 'Call Pilots: edited call (' || array_to_string(changed, ', ') || ')', 'interview', p_id::text);
  return jsonb_build_object('ok', true, 'id', p_id, 'changed', to_jsonb(changed));
end $$;

create or replace function public.cp_import_interviews(p_rows jsonb, p_dry boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb; out jsonb := '[]'::jsonb; res text; msg text; who text;
  v_cand text; v_client text; v_role text; v_round text; v_type text; v_date date; v_time time; v_dur int; v_poc text;
  v_notes text; v_tech boolean; v_mode text;
  c_id bigint; cl_id bigint; cl_name text; ex interviews%rowtype; new_id bigint; kind text; has_prev boolean; v_newrole boolean; v_newclient boolean; v_newcand boolean; v_dupe boolean; v_role_left text;
  today date := public.cp_list_today();
  n_add int := 0; n_held int := 0; n_skip int := 0; n_rs int := 0; n_fail int := 0;
  types text[] := array['Recruiter','Technical','Hiring Manager','Leadership','Director','Coding',
                        'System Design','Assessment','Presentation','Cultural Fit','Onsite'];
begin
  perform public.cp_require(true);
  who := coalesce((select name from team_members where id = public.cp_member_id()), public.cp_email());
  if jsonb_typeof(p_rows) <> 'array' then raise exception 'p_rows must be a JSON array'; end if;

  for r in select * from jsonb_array_elements(p_rows) loop
    res := null; msg := null; new_id := null; kind := null; c_id := null; cl_id := null; cl_name := null; v_newrole := false; v_newclient := false; v_newcand := false; v_dupe := false; v_role_left := null;
    begin
      v_cand   := public.cp_clean(r->>'cand');
      v_client := public.cp_clean(r->>'client');
      v_role   := public.cp_clean(r->>'role');
      v_round  := coalesce(public.cp_clean(r->>'round'), 'Round 1');
      v_type   := case when public.cp_clean(r->>'type') = any(types) then public.cp_clean(r->>'type') else 'Technical' end;
      v_date   := nullif(r->>'date', '')::date;
      v_time   := nullif(r->>'time', '')::time;
      v_dur    := coalesce(nullif(regexp_replace(coalesce(r->>'dur', ''), '\D', '', 'g'), '')::int, 60);
      v_poc    := public.cp_clean(r->>'poc');
      v_notes  := public.cp_clean(r->>'notes');
      v_tech   := lower(coalesce(r->>'tech', '')) in ('true', '1', 'yes');
      v_mode   := coalesce(r->>'mode', 'new');

      if v_cand is null or v_client is null or v_date is null then
        res := 'skipped'; msg := (case when v_client is null then 'client' when v_cand is null then 'candidate' else 'date' end) || ' is missing';
      else
        select id into c_id from candidates where public.name_key(name) = public.name_key(v_cand) order by id limit 1;
        select id, name into cl_id, cl_name from clients
         where lower(name) = lower(v_client) or (public.client_key(name) <> '' and public.client_key(name) = public.client_key(v_client))
         order by (lower(name) = lower(v_client)) desc, id limit 1;

        if c_id is null then
          -- new candidate: created with name and Technical POC (unless preview), checked afterwards on the interview card
          v_newcand := true;
          if not p_dry then
            begin
              insert into candidates (name, technical_poc_id) values (v_cand, public.cp_match_member(v_poc)) returning id into c_id;
            exception when unique_violation then
              select id into c_id from candidates where public.name_key(name) = public.name_key(v_cand) order by id limit 1;
              v_newcand := false;
            end;
          end if;
        end if;
        if cl_id is null then
          -- new client: created (unless preview), checked afterwards on the interview card
          v_newclient := true; cl_name := v_client;
          if not p_dry then
            begin
              insert into clients (name) values (v_client) returning id, name into cl_id, cl_name;
            exception when unique_violation then
              select id, name into cl_id, cl_name from clients
               where lower(name) = lower(v_client) or (public.client_key(name) <> '' and public.client_key(name) = public.client_key(v_client))
               order by id limit 1;
              v_newclient := false;
            end;
          end if;
        end if;
        -- a role never used on an interview before is left empty; the interview is still added
        if public.cp_role_key(v_role) <> ''
           and not exists (select 1 from interviews x where public.cp_role_key(x.role) = public.cp_role_key(v_role)) then
          v_role_left := v_role; v_role := null;
        end if;
        v_newrole := false;

        if kind is null and (cl_id is null or c_id is null) then
          res := 'added';                                                   -- preview with a new candidate / client
        elsif kind is null then
          -- identical interview already there (any status): skip
          select * into ex from interviews x
           where x.candidate_id = c_id and x.client_id = cl_id and x.round = v_round
             and ((v_time is null and x.interview_date is null and x.interview_status = 'Date Pending')
                  or (x.interview_date = v_date and x.interview_time = v_time))
           limit 1;
          if found then
            res := 'exists'; new_id := ex.id;
          else
            -- same candidate + client + round still active
            select * into ex from interviews x
             where x.candidate_id = c_id and x.client_id = cl_id and x.round = v_round and v_round <> 'Loop'
               and x.interview_status in ('Scheduled','Date Pending','Completed')
               and (public.cp_role_key(x.role) = '' or public.cp_role_key(v_role) = '' or public.cp_role_key(x.role) = public.cp_role_key(v_role))
             order by x.sort_key desc nulls last limit 1;
            has_prev := found;
            if has_prev and ex.interview_status = 'Date Pending' and v_time is not null then
              -- the list now gives the time of an interview that was waiting for one: fill it in
              if not p_dry then
                update interviews set interview_date = v_date, interview_time = v_time,
                       interview_status = case when v_date < today then 'Completed' else 'Scheduled' end
                 where id = ex.id;
              end if;
              res := 'updated'; new_id := ex.id;
            else
            -- same round already there and the line does not say "reschedule": added as a separate
            -- interview; its card in TTOP asks "Is this a reschedule?"
            v_dupe := has_prev and not (v_mode = 'reschedule' or coalesce(v_notes, '') ~* 'resched');
            if has_prev and v_dupe then has_prev := false; end if;
              if not p_dry then
                insert into interviews (candidate_id, client_id, role, interview_date, interview_time, duration_minutes, round,
                                        interview_type, source, prep_status, interview_status, notes, rescheduled_from, sheet_date,
                                        is_technical, marked_technical_by, import_check)
                values (c_id, cl_id, v_role, case when v_time is null then null else v_date end, v_time, v_dur, v_round,
                        v_type, 'Direct', 'Pending',
                        case when v_time is null then 'Date Pending' when v_date < today then 'Completed' else 'Scheduled' end,
                        public.cp_clean(concat_ws(' · ', v_notes, case when v_time is null then 'Time not in list (' || v_date || ')' end,
                                        case when v_role_left is not null then 'Role in list: ' || v_role_left end)),
                        case when has_prev then ex.id end, today,
                        v_tech and v_round = 'Round 1', case when v_tech and v_round = 'Round 1' then 'Call Pilots import' end,
                        case when v_newcand or v_newclient or v_newrole or v_dupe then jsonb_strip_nulls(jsonb_build_object(
                          'newCandidate', case when v_newcand then true end, 'newClient', case when v_newclient then true end,
                          'newRole', case when v_newrole then true end, 'dupe', case when v_dupe then ex.id end,
                          'src', 'Call Pilots', 'by', who)) end)
                returning id into new_id;
                if has_prev then
                  update interviews set interview_status = 'Rescheduled' where id = ex.id;
                end if;
              end if;
              res := case when has_prev then 'rescheduled' else 'added' end;
            end if;
          end if;
        end if;

      end if;
    exception when others then
      res := 'failed'; msg := sqlerrm;
    end;

    if res in ('added', 'updated') then n_add := n_add + 1;
    elsif res = 'rescheduled' then n_rs := n_rs + 1;
    elsif res = 'failed' then n_fail := n_fail + 1;
    else n_skip := n_skip + 1; end if;
    out := out || jsonb_build_array(jsonb_build_object('result', res, 'message', msg, 'interviewId', new_id, 'newRole', v_newrole, 'newClient', v_newclient, 'newCandidate', v_newcand, 'sameRound', v_dupe, 'roleLeftEmpty', v_role_left,
                                    'cand', v_cand, 'client', v_client, 'round', v_round, 'date', v_date));
  end loop;

  if not p_dry and (n_add + n_rs + n_held + n_fail) > 0 then
    insert into activity_log (actor_email, action, entity)
    values (public.cp_email(), format('Call Pilots import: %s added, %s rescheduled, %s skipped, %s failed',
                                      n_add, n_rs, n_skip, n_fail), 'interviews');
  end if;
  return jsonb_build_object('dry', p_dry, 'added', n_add, 'rescheduled', n_rs, 'review', n_held, 'skipped', n_skip,
                            'failed', n_fail, 'rows', out);
end $$;

do $g$
begin
  revoke all on function public.cp_edit_call(bigint, jsonb), public.cp_import_interviews(jsonb, boolean) from public, anon;
  grant execute on function public.cp_edit_call(bigint, jsonb), public.cp_import_interviews(jsonb, boolean) to authenticated;
end $g$;

-- let the API see the new functions straight away
notify pgrst, 'reload schema';
