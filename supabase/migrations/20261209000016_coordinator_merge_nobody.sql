-- =====================================================================
-- Coordinator merge: an incentive step with no person no longer blocks a merge (2026-12-13)
--
-- When both candidate records have the same round step (for example "Round 2 → Round 3") and one copy
-- has no person (blank or "Record missing"), and neither copy is paid, waiting for approval or reviewed:
-- the copy with a person is kept (the primary record's copy when neither has one) and the other is
-- removed. Unmerge puts it back. Different real people, or a paid / approved / reviewed copy, still block
-- the merge as before.
-- Run after 20261209000015_coordinator_import_assessments.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.co_merge_candidates(p_from bigint, p_into bigint, p_keep jsonb default '{}', p_dry boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare f candidates%rowtype; t candidates%rowtype; r record; n int; x jsonb; mid bigint;
  counts jsonb := '{}'::jsonb; v_moved jsonb := '{}'::jsonb; dups jsonb; blk jsonb := '[]'::jsonb; twice jsonb := '[]'::jsonb;
  v_cancel jsonb := '[]'::jsonb; v_repoint jsonb := '[]'::jsonb; v_removed jsonb := '[]'::jsonb; d record;
begin
  perform public.co_require();
  if p_from is null or p_into is null or p_from = p_into then raise exception 'Choose two different candidates'; end if;
  select * into f from candidates where id = p_from for update;
  select * into t from candidates where id = p_into for update;
  if f.id is null or t.id is null then raise exception 'Candidate not found'; end if;
  if f.merged_into is not null or t.merged_into is not null then raise exception 'One of them is already merged'; end if;

  -- the same call recorded under both records: one copy stays (the one with a Tool Drive person), the other is Cancelled
  select coalesce(jsonb_agg(jsonb_build_object('keep', z.keep, 'drop', z.drp, 'client', z.client_id, 'round', z.round,
                                               'date', z.interview_date, 'time', z.interview_time)), '[]'::jsonb) into dups
    from (select a.client_id, a.round, a.interview_date, a.interview_time,
                 case when a.tool_drive_member_id is not null and b.tool_drive_member_id is null then a.id else b.id end as keep,
                 case when a.tool_drive_member_id is not null and b.tool_drive_member_id is null then b.id else a.id end as drp
            from interviews a join interviews b
              on b.candidate_id = t.id and a.client_id = b.client_id and a.round = b.round
             and b.interview_status not in ('Rescheduled', 'Cancelled')
             and ((a.interview_status = 'Date Pending' and b.interview_status = 'Date Pending')
               or (a.interview_status <> 'Date Pending' and b.interview_status <> 'Date Pending'
                   and a.interview_date = b.interview_date and a.interview_time = b.interview_time))
           where a.candidate_id = f.id and a.interview_status not in ('Rescheduled', 'Cancelled')) z;

  -- the same incentive under both records: the same person and amount -> it is kept once (a paid one first);
  -- different people or amounts -> nothing is merged, fix it by hand first
  for r in select a.id as aid, b.id as bid, a.status as ast, b.status as bst, a.approval_status as aap, b.approval_status as bap,
                  a.reviewed_by as arv, b.reviewed_by as brv, a.recipient_name as aw, b.recipient_name as bw, a.amount as aa, b.amount as ba,
                  a.round_label, a.incentive_type, a.client_id
             from incentives a join incentives b on b.candidate_id = t.id and a.client_id = b.client_id
              and a.round_label = b.round_label and a.incentive_type = b.incentive_type
            where a.candidate_id = f.id loop
    if lower(btrim(r.aw)) = lower(btrim(r.bw)) and r.aa = r.ba and (r.ast = 'Pending' and r.aap <> 'Pending Approval' and r.arv is null) then
      twice := twice || jsonb_build_array(jsonb_build_object('remove', r.aid, 'keep', r.bid, 'label', r.round_label, 'who', r.aw, 'amount', r.aa));
    elsif lower(btrim(r.aw)) = lower(btrim(r.bw)) and r.aa = r.ba and (r.bst = 'Pending' and r.bap <> 'Pending Approval' and r.brv is null) then
      twice := twice || jsonb_build_array(jsonb_build_object('remove', r.bid, 'keep', r.aid, 'label', r.round_label, 'who', r.aw, 'amount', r.aa));
    -- (2026-12-13) the same step with no person on one side (blank or "Record missing"), both unpaid and untouched:
    -- the copy with a person stays (the primary record's copy when neither has one), the other is removed
    elsif r.ast = 'Pending' and coalesce(r.aap, '') <> 'Pending Approval' and r.arv is null
      and r.bst = 'Pending' and coalesce(r.bap, '') <> 'Pending Approval' and r.brv is null
      and (lower(coalesce(btrim(r.aw), '')) in ('', 'record missing') or lower(coalesce(btrim(r.bw), '')) in ('', 'record missing')) then
      if lower(coalesce(btrim(r.bw), '')) in ('', 'record missing') and lower(coalesce(btrim(r.aw), '')) not in ('', 'record missing') then
        twice := twice || jsonb_build_array(jsonb_build_object('remove', r.bid, 'keep', r.aid, 'label', r.round_label, 'who', r.aw, 'amount', r.aa, 'nobody', true));
      else
        twice := twice || jsonb_build_array(jsonb_build_object('remove', r.aid, 'keep', r.bid, 'label', r.round_label, 'who', r.bw, 'amount', r.ba, 'nobody', true));
      end if;
    else
      blk := blk || jsonb_build_array(jsonb_build_object('kind', 'incentive', 'label', r.round_label, 'type', r.incentive_type,
                                                         'ids', jsonb_build_array(r.aid, r.bid), 'who', jsonb_build_array(r.aw, r.bw)));
    end if;
  end loop;
  select blk || coalesce(jsonb_agg(jsonb_build_object('kind', 'closure', 'client', a.client_id, 'ids', jsonb_build_array(a.id, b.id))), '[]'::jsonb)
    into blk from closers a join closers b on b.candidate_id = t.id and a.client_id = b.client_id where a.candidate_id = f.id;
  select blk || coalesce(jsonb_agg(jsonb_build_object('kind', 'assessment', 'ids', jsonb_build_array(a.id, b.id))), '[]'::jsonb)
    into blk from assessments a join assessments b on b.candidate_id = t.id
     and lower(btrim(a.type)) = lower(btrim(b.type)) and lower(btrim(a.tech_role)) = lower(btrim(b.tech_role))
     and a.assessment_date = b.assessment_date and a.client_id is not distinct from b.client_id
   where a.candidate_id = f.id;

  -- rows that move, per table
  for r in select c.conrelid::regclass as tbl, a.attname as col
             from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
            where c.contype = 'f' and c.confrelid = 'public.candidates'::regclass and array_length(c.conkey, 1) = 1
              and c.conrelid <> 'public.candidates'::regclass loop
    execute format('select count(*) from %s where %I = $1', r.tbl, r.col) into n using f.id;
    if n > 0 then counts := counts || jsonb_build_object(r.tbl::text, n); end if;
  end loop;

  if p_dry or jsonb_array_length(blk) > 0 then
    return jsonb_build_object('dry', true, 'from', jsonb_build_object('id', f.id, 'name', f.name), 'into', jsonb_build_object('id', t.id, 'name', t.name),
      'moved', counts, 'duplicates', dups, 'twice', twice, 'blocked', blk);
  end if;

  perform set_config('app.co_freeze', 'on', true);
  perform set_config('app.co_note', format('Merge: #%s %s into #%s %s', f.id, f.name, t.id, t.name), true);
  insert into co_merges (from_id, into_id, into_before, from_before, by) values (f.id, t.id, to_jsonb(t), to_jsonb(f), public.co_actor())
  returning id into mid;

  -- ids of every row that moves (collected first: moving interviews also moves their incentives)
  for r in select c.conrelid::regclass as tbl, a.attname as col
             from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
            where c.contype = 'f' and c.confrelid = 'public.candidates'::regclass and array_length(c.conkey, 1) = 1
              and c.conrelid <> 'public.candidates'::regclass loop
    if exists (select 1 from pg_attribute where attrelid = r.tbl and attname = 'id' and not attisdropped) then
      execute format('select coalesce(jsonb_agg(id), ''[]''::jsonb) from %s where %I = $1', r.tbl, r.col) into x using f.id;
      if jsonb_array_length(x) > 0 then v_moved := v_moved || jsonb_build_object(r.tbl::text, jsonb_build_object('col', r.col, 'ids', x)); end if;
    end if;
  end loop;

  -- 1. the same incentive twice: the extra copy is removed (kept in co_merges for unmerge)
  for d in select (e ->> 'remove')::bigint as rid from jsonb_array_elements(twice) e loop
    select v_removed || jsonb_build_array(to_jsonb(y)) into v_removed from incentives y where y.id = d.rid;
    delete from incentives where id = d.rid;
  end loop;
  -- 2. one copy of each double call: the other is Cancelled, its incentives point at the kept one
  for d in select (e ->> 'keep')::bigint as keep, (e ->> 'drop')::bigint as drp from jsonb_array_elements(dups) e loop
    select v_repoint || coalesce(jsonb_agg(jsonb_build_array(y.id, y.interview_id)), '[]'::jsonb) into v_repoint from incentives y where y.interview_id = d.drp;
    update incentives set interview_id = d.keep where interview_id = d.drp;
    select v_cancel || jsonb_build_array(jsonb_build_object('id', y.id, 'status', y.interview_status, 'notes', y.notes)) into v_cancel
      from interviews y where y.id = d.drp;
    update interviews set interview_status = 'Cancelled',
           notes = concat_ws(E'\n', nullif(notes, ''), format('Duplicate of interview #%s (candidate records merged)', d.keep))
     where id = d.drp;
  end loop;
  -- 3. move every row to the kept record
  for r in select c.conrelid::regclass as tbl, a.attname as col
             from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
            where c.contype = 'f' and c.confrelid = 'public.candidates'::regclass and array_length(c.conkey, 1) = 1
              and c.conrelid <> 'public.candidates'::regclass loop
    execute format('update %s set %I = $1 where %I = $2', r.tbl, r.col, r.col) using t.id, f.id;
  end loop;
  -- 4. the POCs the coordinator picked; empty details are filled from the other record
  --    (email and phone are unique in TTOP: the archived record gives them up first)
  update candidates set email = case when coalesce(btrim(t.email), '') = '' then null else email end,
                        phone = case when coalesce(btrim(t.phone), '') = '' then null else phone end
   where id = f.id;
  update candidates set
    technical_poc_id = case when p_keep ->> 'technical_poc_id' = 'from' then f.technical_poc_id else t.technical_poc_id end,
    marketing_poc = case when p_keep ->> 'marketing_poc' = 'from' then f.marketing_poc else t.marketing_poc end,
    recruiter_poc_id = case when p_keep ->> 'recruiter_poc_id' = 'from' then f.recruiter_poc_id
                            else coalesce(t.recruiter_poc_id, case when p_keep ? 'recruiter_poc_id' then null else f.recruiter_poc_id end) end,
    location = coalesce(nullif(btrim(t.location), ''), f.location),
    phone = coalesce(nullif(btrim(t.phone), ''), f.phone),
    email = coalesce(nullif(btrim(t.email), ''), f.email),
    active = t.active or f.active
   where id = t.id;
  -- 5. the other record is archived, never deleted
  update candidates set merged_into = t.id, archived_at = now(), active = false where id = f.id;
  update co_merges set moved = v_moved, cancelled = v_cancel, repointed = v_repoint, removed = v_removed where id = mid;
  insert into audit_log (actor, entity, entity_id, candidate_id, action, changes, note)
  values (public.co_actor(), 'candidates', t.id, t.id, 'merge', jsonb_build_object('merged', jsonb_build_array(f.id, f.name), 'merge_id', mid), null),
         (public.co_actor(), 'candidates', f.id, f.id, 'merge', jsonb_build_object('merged_into', jsonb_build_array(t.id, t.name), 'merge_id', mid), null);
  insert into activity_log (actor_email, action, entity, entity_id)
  values (public.co_actor(), format('Coordinator: merged candidate %s (#%s) into %s (#%s)', f.name, f.id, t.name, t.id), 'candidates', t.id);
  perform set_config('app.co_freeze', '', true);
  perform set_config('app.co_note', '', true);
  return jsonb_build_object('dry', false, 'mergeId', mid, 'from', jsonb_build_object('id', f.id, 'name', f.name), 'into', jsonb_build_object('id', t.id, 'name', t.name),
    'moved', counts, 'duplicates', dups, 'twice', twice, 'blocked', blk);
end $$;
