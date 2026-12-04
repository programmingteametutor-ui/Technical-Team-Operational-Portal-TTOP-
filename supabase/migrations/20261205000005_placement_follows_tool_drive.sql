-- =====================================================================
-- Placement incentive follows the Tool Drive (2026-12-05)
--
-- Problem: the placement share for the Tool Drive (Rs 2,000) was made out to whoever was the Tool
-- Drive when the interview was marked Placed. When the Tool Drive was changed later (or the closer
-- list named someone else), the share stayed with the old person - e.g. "Pradeep" kept it while the
-- interview and the closer list say "Venkatesh". Only an empty share was ever filled in.
-- Fix:
--   1. The month-end closer list decides the Tool Drive when it names one; otherwise the interview's.
--   2. An unpaid share moves to the current Tool Drive. Paid incentives, edits waiting for approval
--      and incentives an admin edited by hand are never changed.
--   3. Every interview and closer is recalculated.
--
-- PREVIEW FIRST: as it is, this file changes nothing in the data - it shows what WOULD change.
-- Look at the result, then in step 2 below change the word false to true on the line that starts
-- with  apply_changes  and run it again. The new rule (step 1) is saved in both runs.
-- Run after 20261205000004. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

set statement_timeout = 0;

-- ---------- 1. The placement rule ----------
create or replace function public._placement_incentives(
  p_cand bigint, p_client bigint, p_td text, p_date date, p_int bigint, p_move_date boolean)
returns void language plpgsql security definer set search_path = public as $$
declare ktd text; poc_name text; poc_id bigint; td text := btrim(coalesce(p_td, '')); td_id bigint; td_team boolean; same boolean;
  earlier boolean; pdate date; m0 date;
begin
  if exists (select 1 from incentives where candidate_id = p_cand and client_id = p_client
             and round_label = 'Final' and incentive_type like 'Final + Placed%' and status = 'Paid') then
    return;
  end if;
  -- no Tool Drive given -> the interview's (the Placed / Final one first)
  if td = '' then
    select coalesce((select tm.name from team_members tm where tm.id = x.tool_drive_member_id), btrim(x.tool_drive)) into td
      from interviews x
     where x.candidate_id = p_cand and x.client_id = p_client and coalesce(btrim(x.tool_drive), '') <> ''
       and coalesce(x.interview_status, '') not in ('Cancelled', 'Rescheduled') and coalesce(x.round, '') <> 'Loop'
     order by (x.placement_status = 'Placed') desc nulls last, (x.round = 'Final') desc nulls last, x.interview_date desc nulls last, x.id desc
     limit 1;
    td := coalesce(td, '');
  end if;
  -- NEW: the month-end closer list decides the Tool Drive when it names one
  select nullif(btrim(k.tool_drive), '') into ktd from closers k
   where k.candidate_id = p_cand and k.client_id = p_client order by k.closer_month desc limit 1;
  if ktd is not null then td := ktd; end if;
  td_id := case when td = '' then null else public.cp_match_member(td) end;
  td := public.tm_canon(td);                                   -- "Vamsi P" -> the member's real name
  select c.technical_poc_id, tm.name into poc_id, poc_name from candidates c
    left join team_members tm on tm.id = c.technical_poc_id where c.id = p_cand;
  td_team := td <> '' and public.is_team_name(td);
  same := td_team and poc_id is not null and td_id = poc_id;   -- really the same person

  -- placed before with another client -> no Candidate POC incentive
  pdate := coalesce((select min(x.interview_date) from interviews x
                      where x.candidate_id = p_cand and x.client_id = p_client and x.placement_status = 'Placed'), p_date);
  m0 := date_trunc('month', pdate)::date;
  earlier := exists (select 1 from closers c where c.candidate_id = p_cand and c.client_id <> p_client and c.closer_month < m0)
          or exists (select 1 from interviews x where x.candidate_id = p_cand and x.client_id <> p_client
                       and x.placement_status = 'Placed' and x.interview_date < pdate);
  if earlier then
    delete from incentives
     where candidate_id = p_cand and client_id = p_client and round_label = 'Final'
       and status = 'Pending' and approval_status <> 'Pending Approval' and reviewed_by is null
       and incentive_type in ('Final + Placed (Candidate POC)', 'Final + Placed (Tool Drive & Candidate POC)');
    poc_name := null;
    same := false;
  end if;

  -- remove unpaid rows that no longer fit
  delete from incentives
   where candidate_id = p_cand and client_id = p_client and round_label = 'Final'
     and status = 'Pending' and approval_status <> 'Pending Approval' and reviewed_by is null
     and ( (same and incentive_type in ('Final + Placed (Tool Drive)', 'Final + Placed (Candidate POC)'))
        or (not same and incentive_type = 'Final + Placed (Tool Drive & Candidate POC)')
        or (td <> '' and not td_team and incentive_type = 'Final + Placed (Tool Drive)' and recipient_name = '') );

  if same then
    insert into incentives (candidate_id, client_id, interview_id, round_label, incentive_type, recipient_name, amount, event_date)
    values (p_cand, p_client, p_int, 'Final', 'Final + Placed (Tool Drive & Candidate POC)', td, 4000, p_date)
    on conflict (candidate_id, client_id, round_label, incentive_type)
    do update set
      recipient_name = case when incentives.status = 'Pending' and incentives.approval_status <> 'Pending Approval'
                                 and incentives.reviewed_by is null and excluded.recipient_name <> ''
                            then excluded.recipient_name else incentives.recipient_name end,
      event_date = case when p_move_date and incentives.status = 'Pending' then excluded.event_date else incentives.event_date end;
  else
    if td = '' or td_team then
      insert into incentives (candidate_id, client_id, interview_id, round_label, incentive_type, recipient_name, amount, event_date)
      values (p_cand, p_client, p_int, 'Final', 'Final + Placed (Tool Drive)', td, 2000, p_date)
      on conflict (candidate_id, client_id, round_label, incentive_type)
      do update set
        -- NEW: an unpaid share follows the current Tool Drive (an admin's own edit is kept)
        recipient_name = case when incentives.recipient_name = '' or (excluded.recipient_name <> ''
                                   and incentives.status = 'Pending' and incentives.approval_status <> 'Pending Approval'
                                   and incentives.reviewed_by is null)
                              then excluded.recipient_name else incentives.recipient_name end,
        event_date = case when p_move_date and incentives.status = 'Pending' then excluded.event_date else incentives.event_date end;
    end if;
    if poc_name is not null then
      insert into incentives (candidate_id, client_id, interview_id, round_label, incentive_type, recipient_name, amount, event_date)
      values (p_cand, p_client, p_int, 'Final', 'Final + Placed (Candidate POC)', poc_name, 2000, p_date)
      on conflict (candidate_id, client_id, round_label, incentive_type)
      do update set event_date = case when p_move_date and incentives.status = 'Pending' then excluded.event_date else incentives.event_date end;
    end if;
  end if;
end $$;
revoke all on function public._placement_incentives(bigint, bigint, text, date, bigint, boolean) from public, anon, authenticated;

-- ---------- 2. Recalculate everything with the fixed rule (preview unless apply_changes = true) ----------
create temp table if not exists inc_fix_out5 (change text, candidate text, client text, incentive text, recipient text,
                                             amount numeric, event_date date, before text);
truncate inc_fix_out5;

do $fix$
declare
  apply_changes constant boolean := false;      -- false = preview only; true = save the changes
  res jsonb;
  r record;
begin
  begin
    create temp table inc_snap5 on commit drop as
      select id, candidate_id, client_id, round_label, incentive_type, recipient_name, recipient_member_id, amount, event_date
        from incentives;

    -- link recipients that only an alias / unique first name identifies
    update incentives set recipient_name = recipient_name
     where recipient_member_id is null and coalesce(btrim(recipient_name), '') <> ''
       and public.cp_match_member(recipient_name) is not null;

    for r in select id from interviews where interview_date is not null order by sort_key loop
      perform public.generate_incentives(r.id);
    end loop;
    for r in select * from closers loop
      perform public._placement_incentives(r.candidate_id, r.client_id, r.tool_drive,
              (r.closer_month + interval '1 month' - interval '1 day')::date, null, false);
    end loop;

    select coalesce(jsonb_agg(d), '[]'::jsonb) into res from (
      select 'added' as change, n.candidate_id, n.client_id, n.round_label || ' · ' || n.incentive_type as inc,
             n.recipient_name as who, n.amount, n.event_date, null::text as before
        from incentives n where not exists (select 1 from inc_snap5 s where s.id = n.id)
      union all
      select 'removed', s.candidate_id, s.client_id, s.round_label || ' · ' || s.incentive_type, s.recipient_name, s.amount, s.event_date, null
        from inc_snap5 s where not exists (select 1 from incentives n where n.id = s.id)
      union all
      select 'changed', n.candidate_id, n.client_id, n.round_label || ' · ' || n.incentive_type, n.recipient_name, n.amount, n.event_date,
             concat_ws(' · ', nullif(s.recipient_name, n.recipient_name),
                       case when s.recipient_member_id is null and n.recipient_member_id is not null then 'was not linked to the person' end,
                       case when s.event_date is distinct from n.event_date then 'date was ' || s.event_date end)
        from incentives n join inc_snap5 s on s.id = n.id
       where s.recipient_name is distinct from n.recipient_name or s.recipient_member_id is distinct from n.recipient_member_id
          or s.event_date is distinct from n.event_date or s.amount is distinct from n.amount) d;

    if not apply_changes then
      raise exception using errcode = 'P0001', message = 'preview';     -- undo everything in this block
    end if;
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'preview' then raise; end if;
  end;

  insert into inc_fix_out5
  select (case when apply_changes then '' else 'WOULD BE ' end) || (e->>'change'), cd.name, cl.name, e->>'inc', e->>'who',
         (e->>'amount')::numeric, (e->>'event_date')::date, e->>'before'
    from jsonb_array_elements(res) e
    left join candidates cd on cd.id = (e->>'candidate_id')::bigint
    left join clients cl on cl.id = (e->>'client_id')::bigint;
  if not exists (select 1 from inc_fix_out5) then
    insert into inc_fix_out5 (change) values ('nothing to change');
  end if;
end $fix$;

notify pgrst, 'reload schema';

-- Result: every incentive added / removed / changed (or that would be, in the preview)
select change, candidate, client, incentive, recipient, amount, event_date, before
  from inc_fix_out5 order by change, event_date, candidate;
