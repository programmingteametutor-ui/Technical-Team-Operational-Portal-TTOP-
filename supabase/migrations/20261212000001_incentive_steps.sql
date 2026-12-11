-- =====================================================================
-- Incentive rules: every round step, any call status, placement in the closer month (2026-12-12)
--
-- 1. A round progression incentive is made whatever the new call's status: Scheduled, Completed,
--    Cancelled, Date Pending, or no date yet. (Was: only calls with a date that were not Cancelled or
--    Date Pending.) A call with no date is dated on the day it was added; the date follows the call once
--    it has one.
-- 2. Each step between two rounds is its own incentive. When a record is missing between two calls:
--      Round 1 by Anil · Round 2 not on record · Round 3 by Chitra
--      ->  Round 1 → Round 2  Rs 100  Anil
--          Round 2 → Round 3  Rs 500  "Record missing"
--    (Was: one "Round 1 → Round 3" Rs 500 to Anil.) A Backfilled round counts as missing: its person is
--    not paid, as before. When the missing round is added later as a real call, its step goes to its
--    Tool Drive person.
-- 3. Placement incentives (Rs 2,000 / Rs 2,000 / Rs 4,000) are dated in the month of the closer list once
--    the candidate is on it: the closure date when it is in that month, else the month's last day.
--    (Was: the interview date until a closure moved it, and a different date in TTOP and the Coordinator.)
-- 4. Placement never pays twice: when the Tool Drive person is also the Technical POC, the Rs 4,000 row is made
--    only if no separate Rs 2,000 row is kept (paid, waiting for approval or edited by an admin); otherwise the
--    two Rs 2,000 rows stay. A kept Rs 4,000 row is not joined by Rs 2,000 rows either.
-- 5. Everything is recalculated with these rules. Unpaid rows an admin edited that break the rules
--    (for example "Round 1 → Round 3", or Round 1 → Round 2 not Rs 100) are listed as "needs a look":
--    they are not changed automatically; correct them on the Incentives page.
--
-- PREVIEW FIRST: as it is, step 5 changes nothing - it lists what WOULD change. Look at the result, then
-- change false to true on the line that starts with  apply_changes  and run again. Steps 1-4 (the rules)
-- are saved in both runs.
-- Paid incentives, edits waiting for approval, incentives an admin reviewed and incentives of a closed
-- month are never changed (a closed month is listed as "skipped").
-- Run after 20261211000001_syncs_off.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

set statement_timeout = 0;

-- ---------- 1 + 2. Round progression ----------
create or replace function public.generate_incentives(p_interview bigint) returns void
language plpgsql security definer set search_path = public as $$
declare i interviews%rowtype; p interviews%rowtype; ptd text; ok boolean; ok_k boolean; dated boolean; d date;
  i_live boolean; k int; lbl text; who text; amt int; want text[] := '{}'; dsts text[] := '{}';
  prog constant text := 'Round progression (previous Tool Drive)';
begin
  select * into i from interviews where id = p_interview;
  if not found or i.round = 'Loop' then return; end if;

  if coalesce(i.backfilled, false) then
    -- a Backfilled round (history only) makes no incentive itself
    delete from incentives where interview_id = i.id and incentive_type = prog
       and status = 'Pending' and approval_status <> 'Pending Approval' and reviewed_by is null;
  else
    -- the date: the call's date, else the day it was added (it follows the call once it has a date)
    d := coalesce(i.interview_date, (i.created_at at time zone 'Asia/Kolkata')::date);
    i_live := i.interview_status not in ('Cancelled', 'Date Pending', 'Rescheduled') and i.interview_date is not null;
    -- which call of this round gives the date and the link: the first live call (never a Rescheduled one);
    -- with no live call, the first other call (Cancelled / Date Pending), so two calls do not flip
    dated := i.interview_status <> 'Rescheduled' and not exists (
      select 1 from interviews y
       where y.candidate_id = i.candidate_id and y.client_id = i.client_id and y.id <> i.id and y.round = i.round
         and y.interview_status <> 'Rescheduled'
         and ( (y.interview_status not in ('Cancelled', 'Date Pending') and y.interview_date is not null
                and (not i_live or (y.sort_key, y.id) < (i.sort_key, i.id)))
            or ((y.interview_status in ('Cancelled', 'Date Pending') or y.interview_date is null) and not i_live and y.id < i.id) ));

    -- the previous round that really took place (not Cancelled / Date Pending / Backfilled)
    select * into p from interviews x
     where x.candidate_id = i.candidate_id and x.client_id = i.client_id and x.id <> i.id
       and x.interview_status not in ('Cancelled', 'Date Pending') and x.interview_date is not null
       and x.round <> 'Loop' and not coalesce(x.backfilled, false) and x.round_rank < i.round_rank
     order by x.round_rank desc, x.sort_key desc limit 1;

    if found then
      ptd := coalesce((select tm.name from team_members tm where tm.id = p.tool_drive_member_id), public.tm_canon(p.tool_drive));
      ok := ptd = '' or p.tool_drive_member_id is not null or public.is_team_name(ptd);
      -- the placing round's person receives only the placement incentive
      ok := ok and p.placement_status is distinct from 'Placed'
               and not exists (select 1 from closers k where k.candidate_id = i.candidate_id and k.client_id = i.client_id
                                                      and k.round_placed = p.round);
      -- the steps: Round k → Round k+1 from the previous round up to this one (Final follows any round directly)
      for k in p.round_rank .. (case when i.round ~ '^Round [0-9]+$' and p.round ~ '^Round [0-9]+$' then i.round_rank - 1 else p.round_rank end) loop
        if i.round ~ '^Round [0-9]+$' and p.round ~ '^Round [0-9]+$' then
          lbl := 'Round ' || k || ' → Round ' || (k + 1);
          amt := case when k + 1 = 2 then 100 else 500 end;
          dsts := dsts || ('Round ' || (k + 1));
        else
          lbl := p.round || ' → ' || i.round;
          amt := case when i.round_rank = 2 then 100 else 500 end;
          dsts := dsts || i.round;
        end if;
        who := case when k = p.round_rank then ptd else 'Record missing' end;
        ok_k := case when k = p.round_rank then ok else true end;
        if ok_k then
          want := want || lbl;
          insert into incentives (candidate_id, client_id, interview_id, round_label, incentive_type, recipient_name, amount, event_date)
          values (i.candidate_id, i.client_id, i.id, lbl, prog, who, amt, d)
          on conflict (candidate_id, client_id, round_label, incentive_type)
          do update set recipient_name = excluded.recipient_name,
                        amount       = excluded.amount,
                        -- a step into a missing round keeps the date and link it was made with: its own call, when
                        -- one is added, sets them
                        event_date   = case when dated and lbl like ('% → ' || i.round) then excluded.event_date   else incentives.event_date end,
                        interview_id = case when dated and lbl like ('% → ' || i.round) then excluded.interview_id else incentives.interview_id end
             where incentives.status = 'Pending' and incentives.approval_status <> 'Pending Approval'
               and incentives.reviewed_by is null
               and (incentives.recipient_name is distinct from excluded.recipient_name
                 or incentives.amount is distinct from excluded.amount
                 or (dated and lbl like ('% → ' || i.round)
                     and (incentives.event_date is distinct from excluded.event_date
                       or incentives.interview_id is distinct from excluded.interview_id)));
        else
          delete from incentives
           where candidate_id = i.candidate_id and client_id = i.client_id and round_label = lbl and incentive_type = prog
             and status = 'Pending' and approval_status <> 'Pending Approval' and reviewed_by is null;
        end if;
      end loop;
    end if;

    -- steps that no longer fit: linked to this call, or into a round of this walk by another path
    -- (for example the old "Round 1 → Round 3" when Round 2 is missing)
    delete from incentives x
     where x.candidate_id = i.candidate_id and x.client_id = i.client_id and x.incentive_type = prog
       and x.status = 'Pending' and x.approval_status <> 'Pending Approval' and x.reviewed_by is null
       and not (x.round_label = any(want))
       and (x.interview_id = i.id or split_part(x.round_label, ' → ', 2) = any(dsts || i.round));
  end if;

  -- any round marked Placed (not a Cancelled or Date Pending call)
  if i.placement_status = 'Placed' and i.interview_status not in ('Cancelled', 'Date Pending') then
    perform public._placement_incentives(i.candidate_id, i.client_id,
      coalesce((select tm.name from team_members tm where tm.id = i.tool_drive_member_id), i.tool_drive), i.interview_date, i.id, false);
    if not exists (select 1 from closers k where k.candidate_id = i.candidate_id and k.client_id = i.client_id) then
      update incentives set closer_check = 'Waiting for closer list'
       where candidate_id = i.candidate_id and client_id = i.client_id
         and incentive_type like 'Final + Placed%' and status = 'Pending' and closer_check is null;
    end if;
  end if;
end $$;

-- the interview trigger: a Cancelled / Date Pending call keeps its progression incentive now; which steps
-- still fit is decided by generate_incentives above
create or replace function public.trg_interview_incentives() returns trigger
language plpgsql security definer set search_path = public as $$
declare r bigint;
begin
  if current_setting('app.co_freeze', true) = 'on' then return new; end if;
  delete from incentives x
   where x.interview_id = new.id and x.status = 'Pending' and x.approval_status <> 'Pending Approval'
     and ( new.round = 'Loop'
        or (x.incentive_type like 'Final + Placed%'
            and (new.interview_status in ('Cancelled', 'Date Pending') or new.interview_date is null
                 or (new.placement_status is distinct from 'Placed'
                     and not exists (select 1 from closers k where k.candidate_id = new.candidate_id and k.client_id = new.client_id))))) ;
  perform generate_incentives(new.id);
  for r in select id from interviews
           where candidate_id = new.candidate_id and client_id = new.client_id and id <> new.id loop
    perform generate_incentives(r);
  end loop;
  return new;
end $$;

-- ---------- 3. Placement: dated in the closer list's month ----------
create or replace function public._placement_incentives(
  p_cand bigint, p_client bigint, p_td text, p_date date, p_int bigint, p_move_date boolean)
returns void language plpgsql security definer set search_path = public as $$
declare ktd text; poc_name text; poc_id bigint; td text := btrim(coalesce(p_td, '')); td_id bigint; td_team boolean; same boolean;
  earlier boolean; first_client bigint; km date; kd date;
begin
  if exists (select 1 from incentives where candidate_id = p_cand and client_id = p_client
             and round_label = 'Final' and incentive_type like 'Final + Placed%' and status = 'Paid') then
    return;
  end if;
  -- NEW: on the closer list -> the incentive belongs to the closer list's month (the closure date when it is
  -- in that month, else the month's last day), whatever date the caller gave
  select k.closer_month, k.closure_date into km, kd from closers k
   where k.candidate_id = p_cand and k.client_id = p_client order by k.closer_month desc limit 1;
  if km is not null then
    p_date := case when kd is not null and date_trunc('month', kd)::date = km then kd
                   else (km + interval '1 month' - interval '1 day')::date end;
    p_move_date := true;
  end if;
  p_date := coalesce(p_date, (now() at time zone 'Asia/Kolkata')::date);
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
  -- the month-end closure decides the Tool Drive when it names one (its linked person first)
  select nullif(btrim(coalesce((select tm.name from team_members tm where tm.id = k.tool_drive_member_id), k.tool_drive, '')), '')
    into ktd from closers k
   where k.candidate_id = p_cand and k.client_id = p_client order by k.closer_month desc limit 1;
  if ktd is not null then td := ktd; end if;
  td_id := case when td = '' then null else public.cp_match_member(td) end;
  td := public.tm_canon(td);
  select c.technical_poc_id, tm.name into poc_id, poc_name from candidates c
    left join team_members tm on tm.id = c.technical_poc_id where c.id = p_cand;
  td_team := td <> '' and public.is_team_name(td);
  same := td_team and poc_id is not null and td_id = poc_id;

  -- the Technical POC is paid once per candidate, ever: for the first closure (earliest closure date),
  -- unless the coordinator chose another closure (closers.poc_here), or it was already paid
  select z.client_id into first_client from (
      select k.client_id, k.poc_here as pick, coalesce(k.closure_date, (k.closer_month + interval '1 month' - interval '1 day')::date) as d
        from closers k where k.candidate_id = p_cand
      union all
      select x.client_id, false, min(x.interview_date)
        from interviews x
       where x.candidate_id = p_cand and x.placement_status = 'Placed' and x.interview_date is not null
         and not exists (select 1 from closers k2 where k2.candidate_id = p_cand and k2.client_id = x.client_id)
       group by x.client_id) z
   order by z.pick desc, z.d asc nulls last, z.client_id
   limit 1;
  earlier := (first_client is not null and first_client <> p_client)
          or exists (select 1 from incentives y where y.candidate_id = p_cand and y.client_id <> p_client and y.status = 'Paid'
                        and y.incentive_type in ('Final + Placed (Candidate POC)', 'Final + Placed (Tool Drive & Candidate POC)'));
  if earlier then
    delete from incentives
     where candidate_id = p_cand and client_id = p_client and round_label = 'Final'
       and status = 'Pending' and approval_status <> 'Pending Approval' and reviewed_by is null
       and incentive_type in ('Final + Placed (Candidate POC)', 'Final + Placed (Tool Drive & Candidate POC)');
    poc_name := null;
    same := false;
  end if;

  -- NEW: never paid twice. A separate Rs 2,000 row that cannot be removed (paid, waiting for approval, edited by an
  -- admin) keeps the two Rs 2,000 rows; a Rs 4,000 row that cannot be removed is not joined by Rs 2,000 rows.
  if same and exists (select 1 from incentives
                       where candidate_id = p_cand and client_id = p_client and round_label = 'Final'
                         and incentive_type in ('Final + Placed (Tool Drive)', 'Final + Placed (Candidate POC)')
                         and (status <> 'Pending' or approval_status = 'Pending Approval' or reviewed_by is not null)) then
    same := false;
  end if;
  if not same and exists (select 1 from incentives
                           where candidate_id = p_cand and client_id = p_client and round_label = 'Final'
                             and incentive_type = 'Final + Placed (Tool Drive & Candidate POC)'
                             and (status <> 'Pending' or approval_status = 'Pending Approval' or reviewed_by is not null)) then
    update incentives set event_date = p_date
     where candidate_id = p_cand and client_id = p_client and round_label = 'Final' and status = 'Pending'
       and incentive_type = 'Final + Placed (Tool Drive & Candidate POC)' and p_move_date and event_date is distinct from p_date;
    return;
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

-- ---------- 5. Recalculate everything (preview unless apply_changes = true) ----------
create temp table if not exists inc_steps_out (change text, candidate text, client text, incentive text, recipient text,
                                               amount numeric, event_date date, before text);
truncate inc_steps_out;

do $fix$
declare
  apply_changes constant boolean := false;      -- false = preview only; true = save the changes
  res jsonb; skipped jsonb := '[]'::jsonb;
  r record;
begin
  begin
    create temp table inc_snap on commit drop as
      select id, candidate_id, client_id, round_label, incentive_type, recipient_name, recipient_member_id, amount, event_date
        from incentives;

    for r in select id, candidate_id, client_id from interviews order by sort_key nulls last, id loop
      begin
        perform public.generate_incentives(r.id);
      exception when sqlstate 'P0001' then      -- a closed month: left as it is
        skipped := skipped || jsonb_build_object('candidate_id', r.candidate_id, 'client_id', r.client_id, 'why', sqlerrm);
      end;
    end loop;
    for r in select * from closers loop
      begin
        perform public._placement_incentives(r.candidate_id, r.client_id, r.tool_drive, null, null, true);
      exception when sqlstate 'P0001' then
        skipped := skipped || jsonb_build_object('candidate_id', r.candidate_id, 'client_id', r.client_id, 'why', sqlerrm);
      end;
    end loop;

    select coalesce(jsonb_agg(d), '[]'::jsonb) into res from (
      select 'added' as change, n.candidate_id, n.client_id, n.round_label || ' · ' || n.incentive_type as inc,
             n.recipient_name as who, n.amount, n.event_date, null::text as before
        from incentives n where not exists (select 1 from inc_snap s where s.id = n.id)
      union all
      select 'removed', s.candidate_id, s.client_id, s.round_label || ' · ' || s.incentive_type, s.recipient_name, s.amount, s.event_date, null
        from inc_snap s where not exists (select 1 from incentives n where n.id = s.id)
      union all
      select 'changed', n.candidate_id, n.client_id, n.round_label || ' · ' || n.incentive_type, n.recipient_name, n.amount, n.event_date,
             concat_ws(' · ', case when s.recipient_name is distinct from n.recipient_name then 'recipient was “' || coalesce(s.recipient_name, '') || '”' end,
                       case when s.event_date is distinct from n.event_date then 'date was ' || s.event_date end,
                       case when s.amount is distinct from n.amount then 'amount was ' || s.amount end)
        from incentives n join inc_snap s on s.id = n.id
       where s.recipient_name is distinct from n.recipient_name or s.event_date is distinct from n.event_date
          or s.amount is distinct from n.amount
      union all
      -- unpaid rows an admin edited that break the rules: listed, not changed
      select 'needs a look (edited by an admin, not changed)', n.candidate_id, n.client_id, n.round_label || ' · ' || n.incentive_type,
             n.recipient_name, n.amount, n.event_date,
             case when m[2]::int <> m[1]::int + 1 then 'not one round step: should be one row per step'
                  else 'amount should be ' || (case when m[2] = '2' then 100 else 500 end) end
        from incentives n, regexp_match(n.round_label, '^Round ([0-9]+) → Round ([0-9]+)$') m
       where n.incentive_type = 'Round progression (previous Tool Drive)' and n.status = 'Pending'
         and (n.reviewed_by is not null or n.approval_status = 'Pending Approval')
         and (m[2]::int <> m[1]::int + 1 or n.amount <> (case when m[2] = '2' then 100 else 500 end))
      union all
      select 'skipped (month closed)', (e ->> 'candidate_id')::bigint, (e ->> 'client_id')::bigint, e ->> 'why', null, null, null, null
        from (select distinct e from jsonb_array_elements(skipped) e) q) d;

    if not apply_changes then
      raise exception using errcode = 'P0001', message = 'preview';     -- undo everything in this block
    end if;
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'preview' then raise; end if;
  end;

  insert into inc_steps_out
  select (case when apply_changes or e->>'change' like 'skipped%' or e->>'change' like 'needs a look%' then '' else 'WOULD BE ' end) || (e->>'change'), cd.name, cl.name, e->>'inc', e->>'who',
         (e->>'amount')::numeric, (e->>'event_date')::date, e->>'before'
    from jsonb_array_elements(res) e
    left join candidates cd on cd.id = (e->>'candidate_id')::bigint
    left join clients cl on cl.id = (e->>'client_id')::bigint;
  if not exists (select 1 from inc_steps_out) then
    insert into inc_steps_out (change) values ('nothing to change');
  end if;
end $fix$;

notify pgrst, 'reload schema';

-- Result: every incentive added / removed / changed (or that would be, in the preview)
select change, candidate, client, incentive, recipient, amount, event_date, before
  from inc_steps_out order by change, event_date, candidate;
