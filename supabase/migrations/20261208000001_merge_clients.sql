-- =====================================================================
-- TTOP · Merge two clients that are the same company (2026-12-08)
-- Example: "UFCU" and "University Federal Credit Union".
--   merge_clients(p_from, p_into, p_dry)
--     p_from  the client that goes away (its name is kept as an alias of p_into)
--     p_into  the client that stays
--     p_dry   true = preview only, nothing changes
-- Every row that points at p_from (interviews, incentives, assessments, closers, and any other
-- table with a foreign key to clients) is moved to p_into.
-- The same call recorded under both names (same candidate, round, date and time) is kept once:
-- the copy with a Tool Drive person stays, the other is set to Cancelled with a note (nothing deleted).
-- If the same incentive, closer or assessment exists under both names, nothing is merged and the
-- preview lists them, so they can be fixed by hand first.
-- clients.aliases: other names of the client; imports and syncs map those names to it.
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================
alter table public.clients add column if not exists aliases text[] not null default '{}';

create or replace function public.merge_clients(p_from bigint, p_into bigint, p_dry boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  f clients%rowtype; t clients%rowtype; r record; n int;
  moved jsonb := '{}'::jsonb; dups jsonb; blk jsonb := '[]'::jsonb; d record;
begin
  if not public.is_admin() then raise exception 'Only an admin can merge clients' using errcode = '42501'; end if;
  if p_from is null or p_into is null or p_from = p_into then raise exception 'Choose two different clients'; end if;
  select * into f from clients where id = p_from for update;
  select * into t from clients where id = p_into for update;
  if f.id is null or t.id is null then raise exception 'Client not found'; end if;

  -- the same call under both names
  select coalesce(jsonb_agg(jsonb_build_object('keep', x.keep, 'drop', x.drp, 'candidateId', x.candidate_id, 'round', x.round,
                                               'date', x.interview_date, 'time', x.interview_time) order by x.interview_date, x.interview_time), '[]'::jsonb)
    into dups
    from (select a.candidate_id, a.round, a.interview_date, a.interview_time,
                 case when a.tool_drive_member_id is not null and b.tool_drive_member_id is null then a.id else b.id end as keep,
                 case when a.tool_drive_member_id is not null and b.tool_drive_member_id is null then b.id else a.id end as drp
            from interviews a join interviews b
              on b.client_id = t.id and a.candidate_id = b.candidate_id and a.round = b.round
             and b.interview_status not in ('Rescheduled', 'Cancelled')
             and ((a.interview_status = 'Date Pending' and b.interview_status = 'Date Pending')
               or (a.interview_status <> 'Date Pending' and b.interview_status <> 'Date Pending'
                   and a.interview_date = b.interview_date and a.interview_time = b.interview_time))
           where a.client_id = f.id and a.interview_status not in ('Rescheduled', 'Cancelled')) x;

  -- rows that would clash and need a decision by hand
  select blk || coalesce(jsonb_agg(jsonb_build_object('kind', 'incentive', 'candidateId', a.candidate_id, 'round', a.round_label, 'type', a.incentive_type, 'ids', jsonb_build_array(a.id, b.id))), '[]'::jsonb)
    into blk from incentives a join incentives b on b.client_id = t.id and a.candidate_id = b.candidate_id and a.round_label = b.round_label and a.incentive_type = b.incentive_type
   where a.client_id = f.id;
  select blk || coalesce(jsonb_agg(jsonb_build_object('kind', 'closer', 'candidateId', a.candidate_id, 'ids', jsonb_build_array(a.id, b.id))), '[]'::jsonb)
    into blk from closers a join closers b on b.client_id = t.id and a.candidate_id = b.candidate_id
   where a.client_id = f.id;
  select blk || coalesce(jsonb_agg(jsonb_build_object('kind', 'assessment', 'candidateId', a.candidate_id, 'ids', jsonb_build_array(a.id, b.id))), '[]'::jsonb)
    into blk from assessments a join assessments b on b.client_id = t.id and a.candidate_id = b.candidate_id
     and lower(btrim(a.type)) = lower(btrim(b.type)) and lower(btrim(a.tech_role)) = lower(btrim(b.tech_role)) and a.assessment_date = b.assessment_date
   where a.client_id = f.id;

  -- how many rows each table would move
  for r in select c.conrelid::regclass as tbl, a.attname as col
             from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
            where c.contype = 'f' and c.confrelid = 'public.clients'::regclass and array_length(c.conkey, 1) = 1 loop
    execute format('select count(*) from %s where %I = $1', r.tbl, r.col) into n using f.id;
    if n > 0 then moved := moved || jsonb_build_object(r.tbl::text, n); end if;
  end loop;

  if p_dry or jsonb_array_length(blk) > 0 then
    return jsonb_build_object('dry', true, 'from', f.name, 'into', t.name, 'moved', moved, 'duplicates', dups, 'blocked', blk);
  end if;

  -- 1. one copy of each double call: the other is Cancelled, its incentives point at the kept one
  for d in select (e->>'keep')::bigint as keep, (e->>'drop')::bigint as drp from jsonb_array_elements(dups) e loop
    update incentives set interview_id = d.keep where interview_id = d.drp;
    update interviews set interview_status = 'Cancelled',
           notes = concat_ws(E'\n', nullif(notes, ''), format('Duplicate of interview #%s (client %s merged into %s)', d.keep, f.name, t.name))
     where id = d.drp;
  end loop;
  -- 2. move every row to the kept client
  for r in select c.conrelid::regclass as tbl, a.attname as col
             from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
            where c.contype = 'f' and c.confrelid = 'public.clients'::regclass and array_length(c.conkey, 1) = 1 loop
    execute format('update %s set %I = $1 where %I = $2', r.tbl, r.col, r.col) using t.id, f.id;
  end loop;
  -- 3. the old name (and its aliases) become aliases of the kept client
  update clients set aliases = (select coalesce(array_agg(distinct x order by x), '{}') from unnest(t.aliases || f.aliases || f.name) x
                                 where lower(btrim(x)) <> lower(btrim(t.name)))
   where id = t.id;
  delete from clients where id = f.id;

  insert into activity_log (actor_email, action, entity, entity_id)
  values (auth.jwt() ->> 'email', format('Merged client %s into %s (%s duplicate call(s) cancelled)', f.name, t.name, jsonb_array_length(dups)), 'clients', t.id);
  return jsonb_build_object('dry', false, 'from', f.name, 'into', t.name, 'moved', moved, 'duplicates', dups, 'blocked', blk);
end $$;
revoke all on function public.merge_clients(bigint, bigint, boolean) from public, anon;
grant execute on function public.merge_clients(bigint, bigint, boolean) to authenticated;

notify pgrst, 'reload schema';
select 'merge_clients ready' as result;
