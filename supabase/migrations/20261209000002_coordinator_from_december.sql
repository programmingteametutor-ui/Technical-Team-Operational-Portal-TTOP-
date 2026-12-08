-- =====================================================================
-- Coordinator Portal: data from December 2026 onwards only (2026-12-09)
--
-- The Coordinator Portal shows interviews, Date Pending, missing earlier rounds, closures,
-- incentives, a candidate's calls / closures / incentives and the login alerts from
-- co_start() (1 Dec 2026, the month the portal started) onwards. Earlier months are not shown.
-- Nothing is deleted, and TTOP and Call Pilots are not changed. The round-sequence check still
-- looks at all earlier rounds, so an old Round 1 is not asked for again.
-- To move the start, change the date in co_start() below and run this file again.
-- Run after 20261209000001_coordinator.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.co_start() returns date
language sql immutable as $$ select date '2026-12-01' $$;


create or replace function public.co_lookups() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return jsonb_build_object(
    'today', public.co_today(), 'start', public.co_start(),
    'members', coalesce((select jsonb_agg(jsonb_build_object('id', tm.id, 'name', tm.name, 'team', tm.call_pilot_team,
                 'poc', tm.is_technical_poc, 'td', tm.is_tool_drive or coalesce(tm.is_call_pilot, false), 'alias', tm.tool_drive_alias) order by tm.name)
                 from team_members tm), '[]'::jsonb),
    'clients', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'aliases', c.aliases) order by c.name) from clients c), '[]'::jsonb),
    'recruiters', coalesce((select jsonb_agg(x order by x) from (select distinct btrim(marketing_poc) x from candidates
                 where coalesce(btrim(marketing_poc), '') <> '' and merged_into is null) z), '[]'::jsonb),
    'locked', coalesce((select jsonb_agg(to_char(m.month, 'YYYY-MM') order by m.month) from incentive_months m where m.locked), '[]'::jsonb));
end $$;

create or replace function public.co_interviews(p_from date, p_to date, p_status text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  if p_status = 'Date Pending' then
    return coalesce((select jsonb_agg(public._co_interview_json(x) order by x.interview_date nulls first, x.id)
                       from interviews x where x.interview_status = 'Date Pending'
                        and coalesce(x.interview_date, x.created_at::date) >= public.co_start()), '[]'::jsonb);
  elsif p_status = 'Missing rounds' then
    return coalesce((select jsonb_agg(public._co_interview_json(x) || jsonb_build_object('missing', to_jsonb(public.co_missing_rounds(x.candidate_id, x.client_id, x.round)))
                       order by x.sort_key desc)
                       from interviews x
                      where x.interview_status not in ('Cancelled', 'Rescheduled') and x.round <> 'Loop' and x.round_rank > 1
                        and x.interview_date between greatest(coalesce(p_from, public.co_today() - 30), public.co_start()) and coalesce(p_to, public.co_today() + 60)
                        and cardinality(public.co_missing_rounds(x.candidate_id, x.client_id, x.round)) > 0), '[]'::jsonb);
  end if;
  return coalesce((select jsonb_agg(public._co_interview_json(x) order by x.sort_key, x.id)
                     from interviews x where x.interview_date between greatest(p_from, public.co_start()) and p_to
                      and (p_status is null or p_status = '' or x.interview_status = p_status)), '[]'::jsonb);
end $$;

create or replace function public.co_pending_list() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'date', q.list_date, 'name', q.candidate_name, 'country', q.country,
           'time', to_char(q.call_time, 'HH24:MI'), 'team', q.team, 'td', coalesce((select name from team_members where id = q.td_member_id), q.td_name),
           'tdId', q.td_member_id, 'flags', q.flags, 'raw', q.raw, 'candidateId', q.candidate_id, 'reason', q.reason, 'created', q.created_at)
           order by q.list_date, q.call_time nulls last, q.id) from co_pending q where q.status = 'open' and q.list_date >= public.co_start()), '[]'::jsonb);
end $$;

create or replace function public.co_alerts() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d0 date := public.co_today(); s0 date := public.co_start();
begin
  perform public.co_require();
  return jsonb_build_object(
    'duplicates', (select count(*) from public._co_dup_pairs()),
    'pendingOld', (select count(*) from co_pending q where q.status = 'open' and q.list_date >= s0 and q.list_date < d0)
                + (select count(*) from interviews x where x.interview_status = 'Date Pending' and coalesce(x.interview_date, x.created_at::date) between s0 and d0 - 1),
    'pendingToday', (select count(*) from co_pending q where q.status = 'open' and q.list_date >= d0),
    'missingRounds', (select count(*) from interviews x
                       where x.interview_status not in ('Cancelled', 'Rescheduled') and x.round <> 'Loop' and x.round_rank > 1
                         and x.interview_date between greatest(d0 - 30, s0) and d0 + 60
                         and cardinality(public.co_missing_rounds(x.candidate_id, x.client_id, x.round)) > 0),
    'closuresIncomplete', (select count(*) from closers k
                            where k.closer_month >= s0 and ((coalesce(btrim(k.tool_drive), '') = '' and k.tool_drive_member_id is null) or k.round_placed is null)));
end $$;

create or replace function public.co_closures(p_month date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'cand', k.candidate_id, 'candName', c.name, 'client', k.client_id, 'clientName', cl.name,
           'parent', k.parent_company, 'role', k.role, 'salary', k.salary, 'amount', k.salary_amount, 'currency', k.salary_currency,
           'unit', k.salary_unit, 'salaryOk', k.salary_ok, 'round', k.round_placed, 'tdId', k.tool_drive_member_id,
           'td', coalesce((select name from team_members where id = k.tool_drive_member_id), k.tool_drive), 'date', k.closure_date,
           'month', k.closer_month, 'pocHere', k.poc_here, 'pocName', (select name from team_members where id = c.technical_poc_id),
           'incentives', coalesce((select jsonb_agg(jsonb_build_object('id', y.id, 'type', y.incentive_type, 'who', y.recipient_name, 'amount', y.amount,
                           'status', y.status, 'date', y.event_date) order by y.id)
                           from incentives y where y.candidate_id = k.candidate_id and y.client_id = k.client_id and y.incentive_type like 'Final + Placed%'), '[]'::jsonb))
           order by k.closure_date, c.name)
           from closers k join candidates c on c.id = k.candidate_id join clients cl on cl.id = k.client_id
          where k.closer_month >= public.co_start() and (p_month is null or k.closer_month = date_trunc('month', p_month)::date)), '[]'::jsonb);
end $$;

create or replace function public.co_incentives(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('id', y.id, 'cand', y.candidate_id, 'candName', c.name, 'client', y.client_id, 'clientName', cl.name,
           'label', y.round_label, 'type', y.incentive_type, 'who', y.recipient_name, 'whoId', y.recipient_member_id, 'amount', y.amount,
           'status', y.status, 'approval', y.approval_status, 'date', y.event_date, 'interview', y.interview_id,
           'locked', public.co_month_locked(y.event_date),
           'reassigned', exists (select 1 from audit_log a where a.entity = 'incentives' and a.entity_id = y.id and a.action = 'update' and a.changes ? 'recipient_name'))
           order by y.event_date, y.id)
           from incentives y join candidates c on c.id = y.candidate_id join clients cl on cl.id = y.client_id
          where y.event_date between greatest(p_from, public.co_start()) and p_to), '[]'::jsonb);
end $$;

create or replace function public.co_months() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('month', to_char(z.m, 'YYYY-MM'), 'count', z.n, 'total', z.t,
           'locked', coalesce(im.locked, false), 'reason', im.reason, 'by', im.by, 'at', im.at) order by z.m desc)
           from (select date_trunc('month', event_date)::date m, count(*) n, sum(amount) t from incentives
                  where event_date >= public.co_start() group by 1) z
           left join incentive_months im on im.month = z.m), '[]'::jsonb);
end $$;

create or replace function public.co_candidate_history(p_id bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare c candidates%rowtype;
begin
  perform public.co_require();
  select * into c from candidates where id = p_id;
  if not found then raise exception 'Candidate not found'; end if;
  return jsonb_build_object(
    'candidate', to_jsonb(c) || jsonb_build_object('poc_name', (select name from team_members where id = c.technical_poc_id)),
    'log', coalesce((select jsonb_agg(jsonb_build_object('at', a.at, 'actor', a.actor, 'entity', a.entity, 'id', a.entity_id,
             'action', a.action, 'changes', a.changes, 'note', a.note) order by a.at desc, a.id desc)
             from (select * from audit_log where candidate_id = p_id order by at desc, id desc limit 400) a), '[]'::jsonb),
    'interviews', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'date', x.interview_date, 'time', to_char(x.interview_time, 'HH24:MI'),
             'client', cl.name, 'round', x.round, 'status', x.interview_status, 'td', x.tool_drive, 'backfilled', x.backfilled,
             'placement', x.placement_status, 'flags', x.co_flags, 'created', x.created_at) order by x.sort_key nulls last, x.id)
             from interviews x join clients cl on cl.id = x.client_id where x.candidate_id = p_id
              and coalesce(x.interview_date, x.created_at::date) >= public.co_start()), '[]'::jsonb),
    'closures', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'client', cl.name, 'month', k.closer_month, 'date', k.closure_date,
             'round', k.round_placed, 'td', coalesce((select name from team_members where id = k.tool_drive_member_id), k.tool_drive),
             'salary', k.salary) order by k.closer_month)
             from closers k join clients cl on cl.id = k.client_id where k.candidate_id = p_id and k.closer_month >= public.co_start()), '[]'::jsonb),
    'incentives', coalesce((select jsonb_agg(jsonb_build_object('id', y.id, 'client', cl.name, 'label', y.round_label, 'type', y.incentive_type,
             'who', y.recipient_name, 'amount', y.amount, 'date', y.event_date, 'status', y.status) order by y.event_date, y.id)
             from incentives y join clients cl on cl.id = y.client_id where y.candidate_id = p_id and y.event_date >= public.co_start()), '[]'::jsonb),
    'merges', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'from', m.from_id, 'into', m.into_id, 'at', m.at, 'by', m.by,
             'undone', m.undone_at, 'fromName', m.from_before ->> 'name') order by m.at desc)
             from co_merges m where m.from_id = p_id or m.into_id = p_id), '[]'::jsonb));
end $$;

revoke all on function public.co_start() from public, anon;
grant execute on function public.co_start() to authenticated;

notify pgrst, 'reload schema';
select 'Coordinator Portal shows data from ' || to_char(public.co_start(), 'DD Mon YYYY') || ' onwards' as result;
