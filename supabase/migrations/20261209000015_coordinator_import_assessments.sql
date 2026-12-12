-- =====================================================================
-- Coordinator Portal: candidates from Excel, Assessments, all candidate details (2026-12-12)
--
-- Adding and updating candidates, assessments and interviews is done in the Coordinator Portal only.
--   * co_import_candidates: rows read from an Excel sheet. A candidate already in the portal (same email,
--     phone or name) gets the details from the sheet; anyone else is added. Blank cells change nothing,
--     and an existing candidate's name is never changed by the sheet. A row that fits two different
--     candidates is not imported (merge them first). p_dry = true only shows what would happen.
--   * co_assessments / co_save_assessment / co_delete_assessment: the Assessments page.
--   * co_add_candidate / co_update_candidate also take experience, domains, date of joining, first and
--     second client, and visa (the fields TTOP used to edit).
-- Run after 20261209000014_coordinator_same_call.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

-- the candidate columns the Coordinator may set (only those that exist in this database)
create or replace function public._co_cand_cols() returns text[]
language sql stable set search_path = public as $$
  select coalesce(array_agg(a.attname::text), '{}') from pg_attribute a
   where a.attrelid = 'public.candidates'::regclass and a.attnum > 0 and not a.attisdropped
     and a.attname = any (array['name', 'location', 'phone', 'email', 'experience', 'assigned_domains', 'technical_poc_id',
       'marketing_poc', 'recruiter_poc_id', 'active', 'date_of_joining', 'first_client_name', 'first_client_sector',
       'second_client_name', 'second_client_sector', 'visa_type', 'visa_start_date', 'visa_end_date']) $$;
revoke all on function public._co_cand_cols() from public, anon, authenticated;

-- set the given columns of one candidate (values as text; '' clears)
create or replace function public._co_cand_set(p_id bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare sets text;
begin
  select string_agg(format('%I = nullif(btrim($2 ->> %L), '''')::%s', a.attname, a.attname, format_type(a.atttypid, a.atttypmod)), ', ')
    into sets from pg_attribute a
   where a.attrelid = 'public.candidates'::regclass and a.attname::text = any (public._co_cand_cols())
     and a.attname not in ('name', 'active') and p ? a.attname::text;
  if sets is not null then execute 'update candidates set ' || sets || ' where id = $1' using p_id, p; end if;
end $$;
revoke all on function public._co_cand_set(bigint, jsonb) from public, anon, authenticated;

-- the extra details (not name / POCs / active, which co_update_candidate handles itself)
create or replace function public._co_cand_extra(p_id bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare x jsonb := '{}'::jsonb; k text;
begin
  foreach k in array array['experience', 'assigned_domains', 'date_of_joining', 'first_client_name', 'first_client_sector',
                           'second_client_name', 'second_client_sector', 'visa_type', 'visa_start_date', 'visa_end_date'] loop
    if p ? k then x := x || jsonb_build_object(k, p -> k); end if;
  end loop;
  if x <> '{}'::jsonb then perform public._co_cand_set(p_id, x); end if;
end $$;
revoke all on function public._co_cand_extra(bigint, jsonb) from public, anon, authenticated;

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
            nullif(p ->> 'technical_poc_id', '')::bigint, nullif(btrim(p ->> 'marketing_poc'), ''), public.co_recruiter_ok(nullif(p ->> 'recruiter_poc_id', '')::bigint),
            coalesce((p ->> 'active')::boolean, true))
    returning * into r;
  exception when unique_violation then
    select * into r from candidates x
     where public.name_key(x.name) = public.name_key(v)
        or (public.phone_key(p ->> 'phone') is not null and public.phone_key(x.phone) = public.phone_key(p ->> 'phone'))
        or (coalesce(btrim(p ->> 'email'), '') <> '' and lower(btrim(x.email)) = lower(btrim(p ->> 'email')))
     limit 1;
    raise exception 'Already in the portal: % (#%)%', coalesce(r.name, v), coalesce(r.id::text, '?'),
      case when r.merged_into is not null then ', merged into #' || r.merged_into else '' end;
  end;
  perform public._co_cand_extra(r.id, p);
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
  perform public._co_cand_extra(p_id, p);
end $$;

-- ---------- Excel import ----------
-- p_rows: [{name, email, phone, location, experience, assigned_domains, technical_poc_id, recruiter_poc_id, marketing_poc,
--           active, date_of_joining, first_client_name, ...}] (blank = leave as it is)
create or replace function public.co_import_candidates(p_rows jsonb, p_dry boolean default true) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  cols text[] := public._co_cand_cols(); r jsonb; x jsonb; v jsonb; k text; i int := 0; nm text;
  ids bigint[]; how text; c candidates%rowtype; cur jsonb; ch jsonb; chk jsonb; nid bigint; err text;
  out jsonb := '[]'::jsonb; n_add int := 0; n_upd int := 0; n_same int := 0; n_bad int := 0;
begin
  perform public.co_require();
  if jsonb_typeof(p_rows) <> 'array' then raise exception 'p_rows must be a list of rows'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'At most 5,000 rows at a time'; end if;
  if not p_dry then perform set_config('app.co_note', 'Excel import', true); end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1; err := null; ch := '{}'::jsonb; nid := null; chk := null; how := null;
    -- clean: only known columns, trimmed text, blank left out
    v := '{}'::jsonb;
    foreach k in array cols loop
      if r ? k and jsonb_typeof(r -> k) <> 'null' and btrim(r ->> k) <> '' then
        v := v || jsonb_build_object(k, btrim(regexp_replace(r ->> k, '\s+', ' ', 'g')));
      end if;
    end loop;
    nm := v ->> 'name';
    if nm is null then
      out := out || jsonb_build_object('i', i, 'act', 'bad', 'error', 'No name'); n_bad := n_bad + 1; continue;
    end if;
    begin
      if v ? 'active' then v := v || jsonb_build_object('active', (v ->> 'active')::boolean::text); end if;
      if v ? 'technical_poc_id' and not exists (select 1 from team_members where id = (v ->> 'technical_poc_id')::bigint) then
        raise exception 'Technical POC not found';
      end if;
      if v ? 'recruiter_poc_id' then perform public.co_recruiter_ok((v ->> 'recruiter_poc_id')::bigint); end if;
      if v ? 'visa_start_date' and v ? 'visa_end_date' and (v ->> 'visa_end_date')::date < (v ->> 'visa_start_date')::date then
        v := v - 'visa_end_date';
      end if;
      -- the same person: email, phone or name (any word order), following a merge to the record kept
      select array_agg(distinct coalesce(m.merged_into, m.id)) into ids from candidates m
       where (v ? 'email' and lower(btrim(m.email)) = lower(v ->> 'email'))
          or (public.phone_key(v ->> 'phone') is not null and public.phone_key(m.phone) = public.phone_key(v ->> 'phone'))
          or public.name_key(m.name) = public.name_key(nm);
      if coalesce(cardinality(ids), 0) > 1 then
        raise exception 'Fits more than one candidate (#%): merge them first', array_to_string(ids, ', #');
      end if;
      if coalesce(cardinality(ids), 0) = 1 then
        select * into c from candidates where id = ids[1];
        how := case when v ? 'email' and lower(btrim(c.email)) = lower(v ->> 'email') then 'email'
                    when public.phone_key(v ->> 'phone') is not null and public.phone_key(c.phone) = public.phone_key(v ->> 'phone') then 'phone'
                    else 'name' end;
        cur := to_jsonb(c);
        foreach k in array cols loop
          if k <> 'name' and v ? k and coalesce(cur ->> k, '') is distinct from (v ->> k)
             and not coalesce(k in ('date_of_joining', 'visa_start_date', 'visa_end_date') and (cur ->> k)::date = (v ->> k)::date, false)
             and not coalesce(k = 'phone' and public.phone_key(cur ->> k) = public.phone_key(v ->> k), false)
             and not coalesce(k = 'email' and lower(cur ->> k) = lower(v ->> k), false) then
            ch := ch || jsonb_build_object(k, v -> k);
          end if;
        end loop;
        if ch = '{}'::jsonb then
          out := out || jsonb_build_object('i', i, 'act', 'same', 'id', c.id, 'name', c.name, 'how', how); n_same := n_same + 1; continue;
        end if;
        if not p_dry then
          if ch ? 'technical_poc_id' or ch ? 'recruiter_poc_id' or ch ? 'marketing_poc' or ch ? 'active' then
            update candidates set
              technical_poc_id = case when ch ? 'technical_poc_id' then (ch ->> 'technical_poc_id')::bigint else technical_poc_id end,
              recruiter_poc_id = case when ch ? 'recruiter_poc_id' then (ch ->> 'recruiter_poc_id')::bigint else recruiter_poc_id end,
              marketing_poc = case when ch ? 'marketing_poc' then ch ->> 'marketing_poc' else marketing_poc end,
              active = case when ch ? 'active' then (ch ->> 'active')::boolean else active end
             where id = c.id;
          end if;
          perform public._co_cand_set(c.id, ch - 'technical_poc_id' - 'recruiter_poc_id' - 'marketing_poc' - 'active');
        end if;
        out := out || jsonb_build_object('i', i, 'act', 'update', 'id', c.id, 'name', c.name, 'how', how,
                 'fields', (select jsonb_agg(z) from jsonb_object_keys(ch) z), 'nameInFile', case when public.name_key(c.name) <> public.name_key(nm) then nm end);
        n_upd := n_upd + 1;
      else
        if p_dry then
          chk := public.co_check_candidate(nm, v ->> 'location', v ->> 'phone', v ->> 'email');
        else
          insert into candidates (name, active) values (nm, coalesce((v ->> 'active')::boolean, true)) returning id into nid;
          update candidates set technical_poc_id = (v ->> 'technical_poc_id')::bigint, recruiter_poc_id = (v ->> 'recruiter_poc_id')::bigint,
                 marketing_poc = v ->> 'marketing_poc' where id = nid;
          perform public._co_cand_set(nid, v - 'name' - 'active' - 'technical_poc_id' - 'recruiter_poc_id' - 'marketing_poc');
        end if;
        out := out || jsonb_build_object('i', i, 'act', 'add', 'id', nid, 'name', nm, 'probable', coalesce(chk -> 'probable', '[]'::jsonb));
        n_add := n_add + 1;
      end if;
    exception when others then
      out := out || jsonb_build_object('i', i, 'act', 'bad', 'name', nm, 'error',
               case when sqlstate = '23505' then 'Already in the portal with another email, phone or name' else sqlerrm end);
      n_bad := n_bad + 1;
    end;
  end loop;
  if not p_dry then
    perform set_config('app.co_note', '', true);
    insert into activity_log (actor_email, action, entity)
    values (public.co_actor(), format('Coordinator: candidates imported from Excel: %s added, %s updated', n_add, n_upd), 'candidates');
  end if;
  return jsonb_build_object('dry', p_dry, 'added', n_add, 'updated', n_upd, 'same', n_same, 'bad', n_bad, 'rows', out);
end $$;

-- ---------- Assessments ----------
create or replace function public.co_assessments() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', a.id, 'cid', a.candidate_id, 'cand', c.name, 'poc', c.technical_poc_id, 'type', a.type,
             'tech', a.tech_role, 'client', a.client_id, 'status', a.status, 'date', a.assessment_date,
             'files', coalesce((select jsonb_agg(f ->> 'name') from jsonb_array_elements(a.files) f), '[]'::jsonb),
             'linked', (select count(*) from interviews i where i.assessment_id = a.id)) order by a.assessment_date desc, a.id desc)
      from assessments a join candidates c on c.id = a.candidate_id
     where c.merged_into is null), '[]'::jsonb);
end $$;

-- p_id null = add. p: {candidate_id, type, tech_role, client_id, status, assessment_date}
create or replace function public.co_save_assessment(p_id bigint, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a assessments%rowtype; v_c bigint; v_type text; v_tech text; v_cl bigint; v_st text; v_d date; d bigint; nm text;
begin
  perform public.co_require();
  if p_id is not null then
    select * into a from assessments where id = p_id for update;
    if not found then raise exception 'Assessment not found'; end if;
  end if;
  v_c := coalesce(nullif(p ->> 'candidate_id', '')::bigint, a.candidate_id);
  v_type := coalesce(nullif(btrim(p ->> 'type'), ''), a.type);
  v_tech := coalesce(nullif(btrim(regexp_replace(p ->> 'tech_role', '\s+', ' ', 'g')), ''), a.tech_role);
  v_cl := case when p ? 'client_id' then nullif(p ->> 'client_id', '')::bigint else a.client_id end;
  v_st := coalesce(nullif(p ->> 'status', ''), a.status, 'Pending');
  v_d := coalesce(nullif(p ->> 'assessment_date', '')::date, a.assessment_date, public.co_today());
  select name into nm from candidates where id = v_c and merged_into is null;
  if nm is null then raise exception 'Choose the candidate'; end if;
  if v_type is null then raise exception 'Choose the assessment type'; end if;
  if v_tech is null then raise exception 'Enter the Tech / Role'; end if;
  if v_st not in ('Pending', 'In Progress', 'Completed') then raise exception 'Status must be Pending, In Progress or Completed'; end if;
  if v_cl is not null and not exists (select 1 from clients where id = v_cl) then raise exception 'Client not found'; end if;
  select x.id into d from assessments x
   where x.candidate_id = v_c and lower(x.type) = lower(v_type) and lower(btrim(x.tech_role)) = lower(v_tech)
     and x.client_id is not distinct from v_cl and x.assessment_date = v_d and x.id is distinct from p_id limit 1;
  if d is not null then raise exception 'This assessment is already in the portal (#%)', d; end if;
  if p_id is null then
    insert into assessments (candidate_id, type, tech_role, client_id, status, assessment_date)
    values (v_c, v_type, v_tech, v_cl, v_st, v_d) returning * into a;
  else
    update assessments set candidate_id = v_c, type = v_type, tech_role = v_tech, client_id = v_cl, status = v_st, assessment_date = v_d
     where id = p_id returning * into a;
  end if;
  insert into activity_log (actor_email, action, entity)
  values (public.co_actor(), format('Coordinator: %s assessment #%s (%s · %s · %s · %s)', case when p_id is null then 'added' else 'edited' end,
          a.id, nm, v_type, v_tech, v_st), 'assessments');
  return jsonb_build_object('id', a.id);
end $$;

create or replace function public.co_delete_assessment(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare a assessments%rowtype; n bigint; nm text;
begin
  perform public.co_require();
  select * into a from assessments where id = p_id for update;
  if not found then raise exception 'Assessment not found'; end if;
  select min(id) into n from interviews where assessment_id = p_id;
  if n is not null then raise exception 'Interview #% is linked to this assessment, so it cannot be deleted', n; end if;
  select name into nm from candidates where id = a.candidate_id;
  delete from assessments where id = p_id;
  insert into activity_log (actor_email, action, entity)
  values (public.co_actor(), format('Coordinator: deleted assessment #%s (%s · %s · %s)', p_id, nm, a.type, a.tech_role), 'assessments');
end $$;

revoke all on function public.co_import_candidates(jsonb, boolean) from public, anon;
revoke all on function public.co_assessments() from public, anon;
revoke all on function public.co_save_assessment(bigint, jsonb) from public, anon;
revoke all on function public.co_delete_assessment(bigint) from public, anon;
grant execute on function public.co_import_candidates(jsonb, boolean) to authenticated;
grant execute on function public.co_assessments() to authenticated;
grant execute on function public.co_save_assessment(bigint, jsonb) to authenticated;
grant execute on function public.co_delete_assessment(bigint) to authenticated;
