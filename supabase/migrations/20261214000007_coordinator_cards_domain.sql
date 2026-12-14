-- =====================================================================
-- Coordinator alert cards: the candidate's domain on each card (2026-12-14)
--
-- co_alert_cards() as in 20261214000005, plus 'domains' (candidates.assigned_domains).
-- Run after 20261214000005_coordinator_alert_cards.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.co_alert_cards() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_today date := (now() at time zone 'Asia/Kolkata')::date; res jsonb;
begin
  perform public.co_require();
  with iv as (
    select i.id, i.candidate_id, cd.name as cand, cl.name as client, i.client_id, i.role, i.round, i.interview_type as type,
           i.duration_minutes as dur, i.interview_status as status, i.interview_date as date, to_char(i.interview_time, 'HH24:MI') as time,
           i.created_at, coalesce(i.is_technical, false) as tech,
           (coalesce(i.interview_type, '') ~* 'assess' or i.source = 'Assessment Based' or i.assessment_id is not null) as asm,
           cd.technical_poc_id as poc, coalesce(cd.active, true) as active, cd.location as loc, nullif(btrim(cd.assigned_domains), '') as domains
      from interviews i join candidates cd on cd.id = i.candidate_id and cd.merged_into is null
      join clients cl on cl.id = i.client_id
     where not coalesce(i.backfilled, false)
       and (i.interview_status = 'Date Pending'
         or (i.interview_status = 'Scheduled' and i.interview_date is not null and i.interview_time is not null
             and ((i.interview_date + i.interview_time) at time zone 'Asia/Kolkata')
                 + case when i.interview_time < time '06:00' then interval '1 day' else interval '0' end >= now()))
  ), js as (
    select iv.*, jsonb_build_object('id', id, 'cand', cand, 'client', client, 'role', role, 'round', round, 'type', type, 'dur', dur,
             'status', status, 'date', date, 'time', time, 'loc', loc, 'domains', domains) as j from iv
  ), np as (
    select distinct on (candidate_id) candidate_id, j from js
     where poc is null and active
       and (round is distinct from 'Round 1' or ((tech or coalesce(type, '') ~* 'technical') and coalesce(dur, 0) >= 60))
     order by candidate_id, date nulls last, time nulls last
  ), fresh as (select * from js where created_at > now() - interval '24 hours')
  select jsonb_build_object(
    'nopoc', coalesce((select jsonb_agg(np.j || jsonb_build_object('candId', np.candidate_id) order by np.j ->> 'date' nulls last, np.j ->> 'time') from np), '[]'::jsonb),
    'pocs', coalesce((select jsonb_agg(jsonb_build_object('id', tm.id, 'name', tm.name,
               'n', (select count(*) from candidates c where c.technical_poc_id = tm.id and c.merged_into is null and coalesce(c.active, true)))
             order by tm.name) from team_members tm where coalesce(tm.is_technical_poc, false)), '[]'::jsonb),
    'asm', coalesce((select jsonb_agg(f.j order by f.date nulls last, f.time) from fresh f where f.asm), '[]'::jsonb),
    'sim', coalesce((select jsonb_agg(f.j || jsonb_build_object('also', o.also) order by f.date nulls last, f.time) from fresh f
             cross join lateral (select jsonb_agg(jsonb_build_object('cand', x.cand, 'date', x.date, 'time', x.time) order by x.date nulls last, x.time) as also
               from js x where x.id <> f.id and x.client_id = f.client_id and x.round is not distinct from f.round and x.candidate_id <> f.candidate_id) o
            where o.also is not null), '[]'::jsonb),
    'day', (select jsonb_build_object('date', v_today, 'all', count(*),
              'tech', count(*) filter (where i.round is distinct from 'Round 1' or coalesce(i.is_technical, false)))
              from interviews i where not coalesce(i.backfilled, false) and (i.created_at at time zone 'Asia/Kolkata')::date = v_today)
  ) into res;
  return res;
end $$;
revoke all on function public.co_alert_cards() from public, anon;
grant execute on function public.co_alert_cards() to authenticated;

notify pgrst, 'reload schema';
