-- =====================================================================
-- Call Pilots: faster "Did you mean" suggestions (2026-12-04)
--
-- cp_import_suggest read every candidate name again for each call (127 calls = 127 full scans).
-- Now one query: the candidate and client names are read once and matched to all the calls together.
-- Same result as 20261204000006. Run after it. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.cp_import_suggest(p_ids bigint[])
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.cp_require();
  return (
    with q as (
      select x.id, x.candidate_id, x.client_id, x.import_check k, public.name_key(cd.name) cand_key, public.client_key(cl.name) cl_key
        from interviews x join candidates cd on cd.id = x.candidate_id join clients cl on cl.id = x.client_id
       where x.id = any(coalesce(p_ids, '{}')) and x.import_check is not null
       limit 200),
    qv as (select q.* from q where public.cp_call_visible(q.id)),
    -- first 3 letters of each word of the new candidates' names
    qp as (select distinct qv.id, left(w, 3) p from qv, regexp_split_to_table(qv.cand_key, ' ') w
            where qv.k ? 'newCandidate' and length(w) >= 2),
    -- every candidate word with one of those beginnings (the candidates are read once)
    cw as (select distinct c.id cid, c.name, left(w, 3) p from candidates c, regexp_split_to_table(public.name_key(c.name), ' ') w
            where length(w) >= 2 and left(w, 3) in (select p from qp)),
    cm as (select distinct qv.id, cw.name from qp join cw on cw.p = qp.p join qv on qv.id = qp.id
            where cw.cid <> qv.candidate_id and public.name_key(cw.name) <> qv.cand_key),
    cr as (select id, jsonb_agg(name order by name) names from
             (select id, name, row_number() over (partition by id order by name) rn from cm) z where rn <= 60 group by id),
    -- clients whose key starts like the new client's key (the clients are read once)
    ck as (select c.id cid, c.name, public.client_key(c.name) k from clients c),
    lm as (select qv.id, ck.name from qv join ck on ck.k <> '' and qv.cl_key <> '' and ck.cid <> qv.client_id
              and left(ck.k, least(3, length(qv.cl_key), length(ck.k))) = left(qv.cl_key, least(3, length(qv.cl_key), length(ck.k)))
            where qv.k ? 'newClient'),
    lr as (select id, jsonb_agg(name order by name) names from
             (select id, name, row_number() over (partition by id order by name) rn from lm) z where rn <= 60 group by id)
    select coalesce(jsonb_object_agg(qv.id::text, jsonb_build_object('cands', coalesce(cr.names, '[]'::jsonb), 'clients', coalesce(lr.names, '[]'::jsonb))), '{}'::jsonb)
      from qv left join cr on cr.id = qv.id left join lr on lr.id = qv.id);
end $$;

do $g$
begin
  revoke all on function public.cp_import_suggest(bigint[]) from public, anon;
  grant execute on function public.cp_import_suggest(bigint[]) to authenticated;
end $g$;

-- let the API see the change straight away
notify pgrst, 'reload schema';
