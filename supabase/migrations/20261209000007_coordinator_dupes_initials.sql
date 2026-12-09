-- =====================================================================
-- Coordinator Portal: duplicates also when a surname is an initial or left out (2026-12-09)
--
-- "Sai Varshith B" (no country) and "Biyyala Sai Varshith" (UK) are the same person but were not
-- suggested: the names are not the same, not the same words in another order, and "Similar name" needs
-- the same country. New suggestion "Same name, a word as an initial or missing": every word of the
-- shorter name is in the other one (a one-letter word counts as that word's initial), at least two
-- whole words are shared (9+ letters together, so "Sai Kumar" alone is not enough) and the countries
-- are the same or one is empty. Only a suggestion: merge, or mark "Not the same person".
-- Run after 20261209000004_coordinator_recruiter_poc.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

-- every word of one name is in the other (a one-letter word = the initial of one of its words)
create or replace function public.co_words_in(a text, b text) returns boolean
language sql immutable parallel safe as $$
  with x as (select array_remove(regexp_split_to_array(lower(btrim(regexp_replace(coalesce(a, ''), '[^A-Za-z]+', ' ', 'g'))), ' '), '') as s,
                    array_remove(regexp_split_to_array(lower(btrim(regexp_replace(coalesce(b, ''), '[^A-Za-z]+', ' ', 'g'))), ' '), '') as l)
  select cardinality(s) >= 2 and not exists (
           select 1 from unnest(s) as t(v)
            where not exists (select 1 from unnest(l) as u(v2) where u.v2 = t.v or (length(t.v) = 1 and left(u.v2, 1) = t.v)))
    from x $$;
create or replace function public.co_words_cover(a text, b text) returns boolean
language sql immutable parallel safe as $$ select public.co_words_in(a, b) or public.co_words_in(b, a) $$;
revoke all on function public.co_words_in(text, text) from public, anon;
revoke all on function public.co_words_cover(text, text) from public, anon;

create or replace function public._co_dup_pairs() returns table (a bigint, b bigint, reasons text[], strong boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  perform set_config('pg_trgm.similarity_threshold', '0.8', true);
  return query
  with c as (select x.id, x.name, public.co_sq(x.name) as sq, public.name_key(x.name) as nk, public.co_loc(x.location) as lk,
                    public.phone_key(x.phone) as pk, nullif(lower(btrim(x.email)), '') as em,
                    (select count(distinct v) from unnest(regexp_split_to_array(lower(btrim(regexp_replace(x.name, '[^A-Za-z]+', ' ', 'g'))), ' ')) as v
                      where length(v) >= 2) as nf
               from candidates x where x.merged_into is null),
  w as (select distinct c.id, t.w from c, unnest(regexp_split_to_array(lower(btrim(regexp_replace(c.name, '[^A-Za-z]+', ' ', 'g'))), ' ')) as t(w) where length(t.w) >= 2),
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
    select x1.id, x2.id, 'Similar name', false
      from candidates x1 join candidates x2 on x1.id < x2.id and x1.name % x2.name
     where x1.merged_into is null and x2.merged_into is null
       and public.co_loc(x1.location) = public.co_loc(x2.location) and public.co_loc(x1.location) <> ''
       and public.co_sq(x1.name) <> public.co_sq(x2.name)
    union all
    -- a surname written as an initial or left out: "Sai Varshith B" / "Biyyala Sai Varshith"
    select g.a, g.b, 'Same name, a word as an initial or missing', false
      from (select w1.id as a, w2.id as b, array_agg(w1.w) as ws, count(*) as n
              from w w1 join w w2 on w1.w = w2.w and w1.id < w2.id
             group by w1.id, w2.id
            having count(*) >= 2) g
      join c c1 on c1.id = g.a join c c2 on c2.id = g.b
     where (g.n = c1.nf or g.n = c2.nf)          -- every whole word of one name is shared (quick check first)
       and (c1.lk = c2.lk or c1.lk = '' or c2.lk = '') and c1.sq <> c2.sq and c1.nk <> c2.nk
       and (select sum(length(v)) from unnest(g.ws) as v) >= 9
       and public.co_words_cover(c1.name, c2.name))
  select p.a, p.b, array_agg(distinct p.r order by p.r), bool_or(p.s)
    from p where not exists (select 1 from co_not_dupes n where n.a = p.a and n.b = p.b)
   group by p.a, p.b;
end $$;
revoke all on function public._co_dup_pairs() from public, anon, authenticated;

notify pgrst, 'reload schema';
select 'Duplicates: a word as an initial or missing' as result;
