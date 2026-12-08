-- =====================================================================
-- Coordinator Portal: Recruiter POC = a person of the HYD Team or the Pradeep Anna Team (2026-12-09)
--
-- candidates.recruiter_poc_id: the candidate's Recruiter POC, a team member whose Call Pilots team is
-- HYD or Pradeep Anna. Set by the coordinator (one by one or by bulk edit); empty until set.
-- Replaces the team-only Recruiter POC of 20261209000003 (that column stays, unused).
-- The names TTOP keeps in marketing_poc stay as they are ("Marketing POC"). TTOP and Call Pilots
-- are not changed.
-- Run after 20261209000003_coordinator_recruiter_team.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

alter table public.candidates add column if not exists recruiter_poc_id bigint references public.team_members(id) on delete set null;
create index if not exists candidates_recruiter_poc on public.candidates (recruiter_poc_id) where recruiter_poc_id is not null;

-- a Recruiter POC must be in the HYD Team or the Pradeep Anna Team (or empty)
create or replace function public.co_recruiter_ok(p_member bigint) returns bigint
language plpgsql stable security definer set search_path = public as $$
begin
  if p_member is null then return null; end if;
  if not exists (select 1 from team_members where id = p_member and call_pilot_team in ('HYD', 'Pradeep Anna')) then
    raise exception 'The Recruiter POC must be a person of the HYD Team or the Pradeep Anna Team';
  end if;
  return p_member;
end $$;
revoke all on function public.co_recruiter_ok(bigint) from public, anon, authenticated;


create or replace function public.co_candidates() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare dups bigint[];
begin
  perform public.co_require();
  select coalesce(array_agg(distinct x), '{}') into dups from public._co_dup_pairs() d, unnest(array[d.a, d.b]) x;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'loc', c.location, 'email', c.email, 'phone', c.phone,
             'active', c.active, 'poc', c.technical_poc_id, 'rec', c.marketing_poc, 'recPoc', c.recruiter_poc_id, 'created', c.created_at::date,
             'n', coalesce(iv.n, 0), 'last', iv.last, 'clients', coalesce(iv.cls, '[]'::jsonb), 'dup', c.id = any(dups),
             'merged', c.merged_into) order by c.name)
      from candidates c
      left join lateral (select count(*) as n, max(x.interview_date) as last, jsonb_agg(distinct x.client_id) as cls
                           from interviews x where x.candidate_id = c.id and x.interview_status <> 'Cancelled') iv on true), '[]'::jsonb);
end $$;

create or replace function public.co_add_candidate(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare chk jsonb; r candidates%rowtype; v text := btrim(regexp_replace(coalesce(p ->> 'name', ''), '\s+', ' ', 'g'));
begin
  perform public.co_require();
  if v = '' then raise exception 'Enter the candidate''s name'; end if;
  chk := public.co_check_candidate(v, p ->> 'location', p ->> 'phone', p ->> 'email');
  if jsonb_array_length(chk -> 'exact') > 0 then
    raise exception 'Already in the portal: % (#%)', chk -> 'exact' -> 0 ->> 'name', chk -> 'exact' -> 0 ->> 'id';
  end if;
  begin
    insert into candidates (name, location, phone, email, technical_poc_id, marketing_poc, recruiter_poc_id, active)
    values (v, nullif(btrim(p ->> 'location'), ''), nullif(btrim(p ->> 'phone'), ''), nullif(btrim(p ->> 'email'), ''),
            nullif(p ->> 'technical_poc_id', '')::bigint, nullif(btrim(p ->> 'marketing_poc'), ''), public.co_recruiter_ok(nullif(p ->> 'recruiter_poc_id', '')::bigint), true)
    returning * into r;
  exception when unique_violation then
    -- TTOP keeps one record per name (any word order), per email and per phone
    select * into r from candidates x
     where public.name_key(x.name) = public.name_key(v)
        or (public.phone_key(p ->> 'phone') is not null and public.phone_key(x.phone) = public.phone_key(p ->> 'phone'))
        or (coalesce(btrim(p ->> 'email'), '') <> '' and lower(btrim(x.email)) = lower(btrim(p ->> 'email')))
     limit 1;
    raise exception 'Already in the portal: % (#%)%', coalesce(r.name, v), coalesce(r.id::text, '?'),
      case when r.merged_into is not null then ', merged into #' || r.merged_into else '' end;
  end;
  return jsonb_build_object('id', r.id, 'name', r.name, 'probable', chk -> 'probable');
end $$;

create or replace function public.co_update_candidate(p_id bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.co_require();
  update candidates c set
    name = case when p ? 'name' and btrim(coalesce(p ->> 'name', '')) <> '' then btrim(regexp_replace(p ->> 'name', '\s+', ' ', 'g')) else c.name end,
    location = case when p ? 'location' then nullif(btrim(p ->> 'location'), '') else c.location end,
    phone = case when p ? 'phone' then nullif(btrim(p ->> 'phone'), '') else c.phone end,
    email = case when p ? 'email' then nullif(btrim(p ->> 'email'), '') else c.email end,
    technical_poc_id = case when p ? 'technical_poc_id' then nullif(p ->> 'technical_poc_id', '')::bigint else c.technical_poc_id end,
    marketing_poc = case when p ? 'marketing_poc' then nullif(btrim(p ->> 'marketing_poc'), '') else c.marketing_poc end,
    recruiter_poc_id = case when p ? 'recruiter_poc_id' then public.co_recruiter_ok(nullif(p ->> 'recruiter_poc_id', '')::bigint) else c.recruiter_poc_id end,
    active = case when p ? 'active' then (p ->> 'active')::boolean else c.active end
  where c.id = p_id and c.merged_into is null;
  if not found then raise exception 'Candidate not found'; end if;
end $$;

create or replace function public.co_bulk_candidates(p_ids bigint[], p jsonb, p_dry boolean default true) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  perform public.co_require();
  if p ? 'recruiter_poc_id' then perform public.co_recruiter_ok(nullif(p ->> 'recruiter_poc_id', '')::bigint); end if;
  select count(*) into n from candidates c
   where c.id = any(coalesce(p_ids, '{}')) and c.merged_into is null
     and ((p ? 'technical_poc_id' and c.technical_poc_id is distinct from nullif(p ->> 'technical_poc_id', '')::bigint)
       or (p ? 'marketing_poc' and c.marketing_poc is distinct from nullif(btrim(p ->> 'marketing_poc'), ''))
       or (p ? 'recruiter_poc_id' and c.recruiter_poc_id is distinct from nullif(p ->> 'recruiter_poc_id', '')::bigint)
       or (p ? 'active' and c.active is distinct from (p ->> 'active')::boolean));
  if not p_dry and n > 0 then
    perform set_config('app.co_note', 'Bulk edit', true);
    update candidates c set
      technical_poc_id = case when p ? 'technical_poc_id' then nullif(p ->> 'technical_poc_id', '')::bigint else c.technical_poc_id end,
      marketing_poc = case when p ? 'marketing_poc' then nullif(btrim(p ->> 'marketing_poc'), '') else c.marketing_poc end,
      recruiter_poc_id = case when p ? 'recruiter_poc_id' then public.co_recruiter_ok(nullif(p ->> 'recruiter_poc_id', '')::bigint) else c.recruiter_poc_id end,
      active = case when p ? 'active' then (p ->> 'active')::boolean else c.active end
     where c.id = any(p_ids) and c.merged_into is null
       and ((p ? 'technical_poc_id' and c.technical_poc_id is distinct from nullif(p ->> 'technical_poc_id', '')::bigint)
         or (p ? 'marketing_poc' and c.marketing_poc is distinct from nullif(btrim(p ->> 'marketing_poc'), ''))
       or (p ? 'recruiter_poc_id' and c.recruiter_poc_id is distinct from nullif(p ->> 'recruiter_poc_id', '')::bigint)
         or (p ? 'active' and c.active is distinct from (p ->> 'active')::boolean));
    perform set_config('app.co_note', '', true);
    insert into activity_log (actor_email, action, entity) values (public.co_actor(), format('Coordinator: bulk edit of %s candidate(s)', n), 'candidates');
  end if;
  return jsonb_build_object('count', n, 'dry', p_dry);
end $$;

-- p_keep also picks the Recruiter POC: {"recruiter_poc_id": "from"|"into"}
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

create or replace function public.co_unmerge(p_merge bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare m co_merges%rowtype; k text; v jsonb; e jsonb; b jsonb;
begin
  perform public.co_require();
  select * into m from co_merges where id = p_merge for update;
  if not found then raise exception 'Merge not found'; end if;
  if m.undone_at is not null then raise exception 'This merge was already undone'; end if;
  if m.at < now() - interval '7 days' then raise exception 'Unmerge is only possible within 7 days of the merge'; end if;
  if exists (select 1 from co_merges x where x.id > m.id and x.undone_at is null and (x.from_id in (m.into_id, m.from_id) or x.into_id = m.from_id)) then
    raise exception 'Undo the later merge of these candidates first';
  end if;
  perform set_config('app.co_freeze', 'on', true);
  perform set_config('app.co_note', format('Unmerge #%s', m.id), true);
  b := m.into_before;
  update candidates set technical_poc_id = nullif(b ->> 'technical_poc_id', '')::bigint, marketing_poc = b ->> 'marketing_poc', recruiter_poc_id = nullif(b ->> 'recruiter_poc_id', '')::bigint,
         location = b ->> 'location', phone = b ->> 'phone', email = b ->> 'email', active = coalesce((b ->> 'active')::boolean, true)
   where id = m.into_id;
  update candidates set merged_into = null, archived_at = null, active = coalesce((m.from_before ->> 'active')::boolean, true),
         email = m.from_before ->> 'email', phone = m.from_before ->> 'phone'
   where id = m.from_id;
  for k, v in select * from jsonb_each(m.moved) loop
    execute format('update %s set %I = $1 where %I = $2 and id in (select (jsonb_array_elements_text($3))::bigint)', k, v ->> 'col', v ->> 'col')
      using m.from_id, m.into_id, v -> 'ids';
  end loop;
  for e in select * from jsonb_array_elements(m.cancelled) loop
    update interviews set interview_status = e ->> 'status', notes = e ->> 'notes' where id = (e ->> 'id')::bigint;
  end loop;
  for e in select * from jsonb_array_elements(m.repointed) loop
    update incentives set interview_id = (e ->> 1)::bigint where id = (e ->> 0)::bigint;
  end loop;
  for e in select * from jsonb_array_elements(m.removed) loop
    insert into incentives overriding system value select * from jsonb_populate_record(null::incentives, e) on conflict do nothing;
  end loop;
  update co_merges set undone_at = now(), undone_by = public.co_actor() where id = m.id;
  insert into audit_log (actor, entity, entity_id, candidate_id, action, changes)
  values (public.co_actor(), 'candidates', m.into_id, m.into_id, 'unmerge', jsonb_build_object('merge_id', m.id, 'restored', m.from_id)),
         (public.co_actor(), 'candidates', m.from_id, m.from_id, 'unmerge', jsonb_build_object('merge_id', m.id));
  perform set_config('app.co_freeze', '', true);
  perform set_config('app.co_note', '', true);
  return jsonb_build_object('ok', true, 'restored', m.from_id);
end $$;

notify pgrst, 'reload schema';
select 'Recruiter POC (HYD / Pradeep Anna team member) ready' as result;
