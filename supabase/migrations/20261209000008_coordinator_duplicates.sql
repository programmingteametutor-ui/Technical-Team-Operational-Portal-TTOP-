-- =====================================================================
-- Coordinator Portal: better duplicate checks for candidates, clients and interviews (2026-12-09)
--
-- Candidates (Candidates > Duplicates), on top of the checks already there:
--   * "Similar name" also when one record has no country (it needed the same country before);
--   * "Same name, one word misspelt": "Abbas Khan Pathan" / "Abbas Khan Phatan" (3+ words, one word a
--     letter or two off);
--   * "Same name, a word as an initial": "Abhishek M" / "Abhishek Muralidharan" when only one record fits;
--   * "Same client, similar name": two records with a call at the same client whose names fit
--     ("Abhishek" / "Abhishek Karre", a misspelt or shortened name).
--   Countries must be the same or one empty. Only suggestions: merge, or "Not the same person".
-- Clients (new): names that are the same company written another way ("Amlrightsource" /
--   "AML RightSource", "Magnum" / "The Magnum Ice Cream Company"). Merge moves every call, closure,
--   incentive... to the client that stays and keeps the other name as an alias (same as TTOP's merge).
-- Interviews (new, from December): the same call saved twice: the same candidate at the same date and
--   time, or the same client and round twice. "Keep this one" cancels the other copy (with a note;
--   nothing is deleted), moves its incentives to the kept call and fills in what the kept call is missing.
-- Adding a candidate also warns about these names (probable).
-- Run after 20261209000007_coordinator_dupes_initials.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create table if not exists public.co_not_dupe_clients (
  a bigint not null, b bigint not null, by text, at timestamptz not null default now(),
  primary key (a, b), check (a < b)
);
create table if not exists public.co_not_dupe_interviews (
  a bigint not null, b bigint not null, by text, at timestamptz not null default now(),
  primary key (a, b), check (a < b)
);
do $g$
declare t text;
begin
  foreach t in array array['co_not_dupe_clients', 'co_not_dupe_interviews'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $g$;

-- ---------- name helpers ----------
-- the words of a name, lower case, letters only
create or replace function public.co_words(t text) returns text[]
language sql immutable parallel safe as $$
  select array_remove(regexp_split_to_array(lower(btrim(regexp_replace(coalesce(t, ''), '[^A-Za-z]+', ' ', 'g'))), ' '), '') $$;

-- edit distance of two short words
create or replace function public.co_lev(a text, b text) returns int
language plpgsql immutable parallel safe as $$
declare la int := length(a); lb int := length(b); prev int[]; cur int[]; i int; j int;
begin
  if a = b then return 0; end if;
  if la = 0 then return lb; end if;
  if lb = 0 then return la; end if;
  prev := array(select generate_series(0, lb));
  for i in 1..la loop
    cur := array[i];
    for j in 1..lb loop
      cur := cur || least(prev[j + 1] + 1, cur[j] + 1, prev[j] + case when substr(a, i, 1) = substr(b, j, 1) then 0 else 1 end);
    end loop;
    prev := cur;
  end loop;
  return prev[lb + 1];
end $$;

-- the same words but one, which is a letter or two off ("Pathan" / "Phatan"); 3+ words, the word 6+ letters
-- ("Kiran" / "Karan" are two names, not a slip)
create or replace function public.co_name_slip(a text, b text) returns boolean
language plpgsql immutable parallel safe as $$
declare wa text[] := public.co_words(a); wb text[] := public.co_words(b); x text[]; y text[];
begin
  if cardinality(wa) <> cardinality(wb) or cardinality(wa) < 3 then return false; end if;
  x := array(select v from unnest(wa) v where not (v = any(wb)));
  y := array(select v from unnest(wb) v where not (v = any(wa)));
  if cardinality(x) <> 1 or cardinality(y) <> 1 or length(x[1]) < 6 or length(y[1]) < 6 then return false; end if;
  return public.co_lev(x[1], y[1]) <= 2;
end $$;

-- every word of the shorter name is in the other (a one-letter word = an initial), with at least one
-- whole word of 4+ letters: "Abhishek" / "Abhishek Karre", "Abhishek M" / "Abhishek Muralidharan"
create or replace function public.co_name_fits(a text, b text) returns boolean
language plpgsql immutable parallel safe as $$
declare wa text[] := public.co_words(a); wb text[] := public.co_words(b); s text[]; l text[];
begin
  if cardinality(wa) = 0 or cardinality(wb) = 0 then return false; end if;
  if cardinality(wa) <= cardinality(wb) then s := wa; l := wb; else s := wb; l := wa; end if;
  if not exists (select 1 from unnest(s) v where length(v) >= 4 and v = any(l)) then return false; end if;
  return not exists (select 1 from unnest(s) as t(v)
                      where not exists (select 1 from unnest(l) as u(v2) where u.v2 = t.v or (length(t.v) = 1 and left(u.v2, 1) = t.v)));
end $$;

do $g$
declare f text;
begin
  foreach f in array array['co_words(text)', 'co_lev(text,text)', 'co_name_slip(text,text)', 'co_name_fits(text,text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
  end loop;
end $g$;

-- ---------- candidates ----------
create or replace function public._co_dup_pairs() returns table (a bigint, b bigint, reasons text[], strong boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  perform set_config('pg_trgm.similarity_threshold', '0.8', true);
  return query
  with c as (select x.id, x.name, public.co_sq(x.name) as sq, public.name_key(x.name) as nk, public.co_loc(x.location) as lk,
                    public.phone_key(x.phone) as pk, nullif(lower(btrim(x.email)), '') as em,
                    (select count(distinct v) from unnest(public.co_words(x.name)) as v where length(v) >= 2) as nf,
                    cardinality(public.co_words(x.name)) as nw
               from candidates x where x.merged_into is null),
  w as (select distinct c.id, t.w from c, unnest(public.co_words(c.name)) as t(w) where length(t.w) >= 2),
  -- pairs sharing two or more words (quick filter for the word rules)
  g as (select w1.id as a, w2.id as b, array_agg(w1.w) as ws, count(*) as n
          from w w1 join w w2 on w1.w = w2.w and w1.id < w2.id
         group by w1.id, w2.id having count(*) >= 2),
  -- records with a call at the same client
  cc as (select distinct coalesce(cd.merged_into, cd.id) as cid, i.client_id
           from interviews i join candidates cd on cd.id = i.candidate_id where i.interview_status <> 'Cancelled'),
  -- "Abhishek M": one whole word and initials
  sh as (select c.* from c where c.nf = 1 and c.nw >= 2),
  shfit as (select s.id as sid, c2.id as cid
              from sh s join w ws on ws.id = s.id and length(ws.w) >= 4
              join w w2 on w2.w = ws.w and w2.id <> s.id
              join c c2 on c2.id = w2.id
             where c2.nf >= 2 and (s.lk = c2.lk or s.lk = '' or c2.lk = '') and public.co_name_fits(s.name, c2.name)),
  p as (
    select c1.id as a, c2.id as b, 'Same name'::text as r, false as s from c c1 join c c2 on c1.sq = c2.sq and c1.id < c2.id
     where c1.sq <> '' and (c1.lk = c2.lk or c1.lk = '' or c2.lk = '')
    union all
    select c1.id, c2.id, 'Same name, words in another order', false from c c1 join c c2 on c1.nk = c2.nk and c1.id < c2.id
     where c1.nk <> '' and c1.sq <> c2.sq and (c1.lk = c2.lk or c1.lk = '' or c2.lk = '')
    union all
    select c1.id, c2.id, 'Same phone', true from c c1 join c c2 on c1.pk = c2.pk and c1.id < c2.id
    union all
    select c1.id, c2.id, 'Same email', true from c c1 join c c2 on c1.em = c2.em and c1.id < c2.id
    union all
    select c1.id, c2.id, 'Similar name', false
      from c c1 join c c2 on c1.id < c2.id and c1.name % c2.name
     where c1.sq <> c2.sq
       and (c1.lk = c2.lk and c1.lk <> '' or ((c1.lk = '' or c2.lk = '') and c1.nw >= 2 and c2.nw >= 2 and c1.nf >= 2 and c2.nf >= 2))
    union all
    select g.a, g.b, 'Same name, a word as an initial or missing', false
      from g join c c1 on c1.id = g.a join c c2 on c2.id = g.b
     where (g.n = c1.nf or g.n = c2.nf)
       and (c1.lk = c2.lk or c1.lk = '' or c2.lk = '') and c1.sq <> c2.sq and c1.nk <> c2.nk
       and (select sum(length(v)) from unnest(g.ws) as v) >= 9
       and public.co_words_cover(c1.name, c2.name)
    union all
    select g.a, g.b, 'Same name, one word misspelt', false
      from g join c c1 on c1.id = g.a join c c2 on c2.id = g.b
     where c1.nf = c2.nf and g.n = c1.nf - 1 and c1.nf >= 3
       and (c1.lk = c2.lk or c1.lk = '' or c2.lk = '') and public.co_name_slip(c1.name, c2.name)
    union all
    select least(f.sid, f.cid), greatest(f.sid, f.cid), 'Same name, a word as an initial', false
      from shfit f where f.sid in (select sid from shfit group by sid having count(distinct cid) = 1)
    union all
    select x.a, x.b, 'Same client, similar name', false
      from (select distinct least(k1.cid, k2.cid) as a, greatest(k1.cid, k2.cid) as b
              from cc k1 join cc k2 on k1.client_id = k2.client_id and k1.cid <> k2.cid) x
      join c c1 on c1.id = x.a join c c2 on c2.id = x.b
     where (c1.lk = c2.lk or c1.lk = '' or c2.lk = '') and c1.sq <> c2.sq
       and (public.co_name_fits(c1.name, c2.name) or public.co_name_slip(c1.name, c2.name) or similarity(c1.name, c2.name) >= 0.6))
  select p.a, p.b, array_agg(distinct p.r order by p.r), bool_or(p.s)
    from p where not exists (select 1 from co_not_dupes n where n.a = p.a and n.b = p.b)
   group by p.a, p.b;
end $$;
revoke all on function public._co_dup_pairs() from public, anon, authenticated;

-- adding a candidate: also warn about a misspelt word or a shortened name
create or replace function public.co_check_candidate(p_name text, p_location text default null, p_phone text default null, p_email text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare sq text := public.co_sq(p_name); nk text := public.name_key(p_name); lk text := public.co_loc(p_location);
  pk text := public.phone_key(p_phone); em text := nullif(lower(btrim(coalesce(p_email, ''))), ''); ex jsonb; pr jsonb;
begin
  perform public.co_require();
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'loc', c.location) order by c.id), '[]'::jsonb) into ex
    from candidates c where c.merged_into is null
     and ((nk <> '' and public.name_key(c.name) = nk) or (sq <> '' and public.co_sq(c.name) = sq and public.co_loc(c.location) = lk));
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'loc', c.location,
           'why', case when pk is not null and public.phone_key(c.phone) = pk then 'Same phone'
                       when em is not null and lower(btrim(c.email)) = em then 'Same email'
                       when public.co_sq(c.name) = sq then 'Same name, other country'
                       when public.co_name_slip(c.name, p_name) then 'Same name, one word misspelt'
                       when public.co_name_fits(c.name, p_name) then 'Same name, shorter or with an initial'
                       else 'Similar name' end) order by c.id), '[]'::jsonb) into pr
    from candidates c
   where c.merged_into is null
     and not ((nk <> '' and public.name_key(c.name) = nk) or (sq <> '' and public.co_sq(c.name) = sq and public.co_loc(c.location) = lk))
     and ((pk is not null and public.phone_key(c.phone) = pk) or (em is not null and lower(btrim(c.email)) = em)
          or (sq <> '' and public.co_sq(c.name) = sq) or (nk <> '' and public.name_key(c.name) = nk)
          or (length(sq) >= 5 and similarity(c.name, p_name) >= 0.6)
          or ((public.co_loc(c.location) = lk or lk = '' or public.co_loc(c.location) = '')
              and (public.co_name_slip(c.name, p_name)
                   or (cardinality(public.co_words(p_name)) >= 2 and cardinality(public.co_words(c.name)) >= 2 and public.co_name_fits(c.name, p_name)))));
  return jsonb_build_object('exact', ex, 'probable', pr);
end $$;

-- ---------- clients ----------
create or replace function public.co_client_duplicates() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  perform set_config('pg_trgm.similarity_threshold', '0.5', true);
  return coalesce((
    with k as (select cl.id, cl.name, public.client_key(cl.name) as k,
                      (select count(*) from interviews i where i.client_id = cl.id) as calls
                 from clients cl where public.client_key(cl.name) <> ''),
    p as (
      select k1.id as a, k2.id as b, 'Same name written another way'::text as r from k k1 join k k2 on k1.k = k2.k and k1.id < k2.id
      union all
      select least(k1.id, k2.id), greatest(k1.id, k2.id), 'One name starts with the other'
        from k k1 join k k2 on k1.id <> k2.id and length(k1.k) >= 5 and length(k2.k) > length(k1.k) and left(k2.k, length(k1.k)) = k1.k
      union all
      select k1.id, k2.id, 'A letter or two off' from k k1 join k k2 on k1.id < k2.id and left(k1.k, 2) = left(k2.k, 2)
       where k1.k <> k2.k and least(length(k1.k), length(k2.k)) >= 5 and abs(length(k1.k) - length(k2.k)) <= 2
         and public.co_lev(k1.k, k2.k) <= case when least(length(k1.k), length(k2.k)) >= 8 then 2 else 1 end
      union all
      select k1.id, k2.id, 'Similar name' from k k1 join k k2 on k1.id < k2.id and k1.k % k2.k
       where k1.k <> k2.k and similarity(k1.k, k2.k) >= 0.6 and least(length(k1.k), length(k2.k)) >= 5),
    q as (select p.a, p.b, array_agg(distinct p.r order by p.r) as reasons from p
           where not exists (select 1 from co_not_dupe_clients n where n.a = p.a and n.b = p.b) group by p.a, p.b)
    select jsonb_agg(jsonb_build_object('a', jsonb_build_object('id', ka.id, 'name', ka.name, 'calls', ka.calls),
                                        'b', jsonb_build_object('id', kb.id, 'name', kb.name, 'calls', kb.calls),
                                        'reasons', q.reasons) order by ka.name, kb.name)
      from q join k ka on ka.id = q.a join k kb on kb.id = q.b), '[]'::jsonb);
end $$;

create or replace function public.co_not_duplicate_client(p_a bigint, p_b bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.co_require();
  insert into co_not_dupe_clients (a, b, by) values (least(p_a, p_b), greatest(p_a, p_b), public.co_actor()) on conflict do nothing;
end $$;

-- TTOP's client merge, unchanged except that the Coordinator Portal may call it too
create or replace function public.merge_clients(p_from bigint, p_into bigint, p_dry boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  f clients%rowtype; t clients%rowtype; r record; n int;
  moved jsonb := '{}'::jsonb; dups jsonb; blk jsonb := '[]'::jsonb; d record;
begin
  -- an admin, or the coordinator through co_merge_clients
  if not (public.is_admin() or current_setting('app.co_client_merge', true) = 'on') then raise exception 'Only an admin can merge clients' using errcode = '42501'; end if;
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

-- the coordinator can merge two clients (TTOP's merge_clients needs an admin)
create or replace function public.co_merge_clients(p_from bigint, p_into bigint, p_dry boolean default true) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb;
begin
  perform public.co_require();
  perform set_config('app.co_client_merge', 'on', true);
  r := public.merge_clients(p_from, p_into, p_dry);
  perform set_config('app.co_client_merge', '', true);
  return r;
end $$;

-- ---------- interviews ----------
create or replace function public.co_interview_duplicates() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((
    with i as (select x.*, coalesce(cd.merged_into, cd.id) as cid
                 from interviews x join candidates cd on cd.id = x.candidate_id
                where x.interview_status not in ('Cancelled', 'Rescheduled')
                  and (x.interview_date >= public.co_start() or x.interview_status = 'Date Pending')),
    p as (
      select i1.id as a, i2.id as b, 'Same candidate, same date and time'::text as r
        from i i1 join i i2 on i1.cid = i2.cid and i1.id < i2.id
       where i1.interview_date = i2.interview_date and i1.interview_time = i2.interview_time
      union all
      select i1.id, i2.id, 'Same client and round twice'
        from i i1 join i i2 on i1.cid = i2.cid and i1.id < i2.id and i1.client_id = i2.client_id and i1.round = i2.round
       where not (coalesce(nullif(lower(btrim(i1.role)), ''), '*') <> coalesce(nullif(lower(btrim(i2.role)), ''), '*')
                  and nullif(btrim(i1.role), '') is not null and nullif(btrim(i2.role), '') is not null)
         and i1.round <> 'Loop'),
    q as (select p.a, p.b, array_agg(distinct p.r order by p.r) as reasons from p
           where not exists (select 1 from co_not_dupe_interviews n where n.a = p.a and n.b = p.b) group by p.a, p.b),
    j as (select x.id, jsonb_build_object('id', x.id, 'candidate', cd.name, 'candidateId', x.cid, 'client', cl.name, 'round', x.round,
                   'role', x.role, 'date', x.interview_date, 'time', to_char(x.interview_time, 'HH24:MI'), 'status', x.interview_status,
                   'td', coalesce(tm.name, x.tool_drive), 'team', x.call_team, 'source', x.source) as o
            from i x join candidates cd on cd.id = x.cid join clients cl on cl.id = x.client_id
            left join team_members tm on tm.id = x.tool_drive_member_id)
    select jsonb_agg(jsonb_build_object('a', ja.o, 'b', jb.o, 'reasons', q.reasons) order by ja.o ->> 'date', ja.o ->> 'time', ja.o ->> 'candidate')
      from q join j ja on ja.id = q.a join j jb on jb.id = q.b), '[]'::jsonb);
end $$;

create or replace function public.co_not_duplicate_interview(p_a bigint, p_b bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.co_require();
  insert into co_not_dupe_interviews (a, b, by) values (least(p_a, p_b), greatest(p_a, p_b), public.co_actor()) on conflict do nothing;
end $$;

-- keep one copy: the other is Cancelled (with a note), its incentives point at the kept call, and the
-- kept call gets what it is missing (Tool Drive person, team, role, call type)
create or replace function public.co_keep_interview(p_keep bigint, p_drop bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare k interviews%rowtype; d interviews%rowtype;
begin
  perform public.co_require();
  select * into k from interviews where id = p_keep for update;
  select * into d from interviews where id = p_drop for update;
  if k.id is null or d.id is null or k.id = d.id then raise exception 'Choose two different calls'; end if;
  update incentives set interview_id = k.id where interview_id = d.id;
  update interviews set interview_status = 'Cancelled',
         notes = concat_ws(E'\n', nullif(notes, ''), format('Duplicate of interview #%s (kept by the coordinator)', k.id))
   where id = d.id;
  update interviews set
         tool_drive_member_id = coalesce(tool_drive_member_id, d.tool_drive_member_id),
         tool_drive = case when tool_drive_member_id is null and tool_drive is null then d.tool_drive else tool_drive end,
         call_team = coalesce(call_team, d.call_team), call_type = coalesce(call_type, d.call_type),
         role = coalesce(nullif(btrim(role), ''), d.role)
   where id = k.id;
  insert into activity_log (actor_email, action, entity, entity_id)
  values (public.co_actor(), format('Coordinator: call #%s cancelled as a duplicate of #%s', d.id, k.id), 'interviews', k.id);
  return jsonb_build_object('kept', k.id, 'cancelled', d.id);
end $$;

do $g$
declare f text;
begin
  foreach f in array array['co_client_duplicates()', 'co_not_duplicate_client(bigint,bigint)', 'co_merge_clients(bigint,bigint,boolean)',
                           'co_interview_duplicates()', 'co_not_duplicate_interview(bigint,bigint)', 'co_keep_interview(bigint,bigint)',
                           'co_check_candidate(text,text,text,text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $g$;

notify pgrst, 'reload schema';
select 'Duplicate checks for candidates, clients and interviews ready' as result;
