-- =====================================================================
-- Incentives: a Backfilled round with a Tool Drive person pays its step (2026-12-13)
--
-- A round added later as Backfilled (for example a November round entered in the Coordinator portal)
-- used to count as missing: the step into the next round showed "Record missing" and its Tool Drive
-- person was not paid. Now:
--   Round 1 by Anil · Round 2 Backfilled by Ben · Round 3 by Chitra
--   ->  Round 1 → Round 2  Rs 100  Anil      (as before)
--       Round 2 → Round 3  Rs 500  Ben       (was "Record missing")
-- When the only earlier rounds on record are Backfilled, the highest Backfilled round with a person gets
-- the step into the next real round (only that one step; Backfilled rounds still make no incentive
-- themselves). A Backfilled round with no person ("taken by the candidate on their own") stays
-- "Record missing". The step is dated on the later call, as before.
--
-- Step 2 recalculates only candidates that have a Backfilled round with a Tool Drive person.
-- Paid incentives, edits waiting for approval, incentives an admin reviewed and incentives of a closed
-- month are never changed (a closed month is listed as "skipped").
-- Run after 20261212000001_incentive_steps.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

set statement_timeout = 0;

-- ---------- 1. The rule ----------
create or replace function public.generate_incentives(p_interview bigint) returns void
language plpgsql security definer set search_path = public as $$
declare i interviews%rowtype; p interviews%rowtype; ptd text; ok boolean; ok_k boolean; dated boolean; d date;
  i_live boolean; k int; bx record; bwho text; lbl text; who text; amt int; want text[] := '{}'; dsts text[] := '{}';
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
    -- (2026-12-13) no real earlier round: the highest Backfilled round with a Tool Drive person starts the walk
    if not found then
      select * into p from interviews x
       where x.candidate_id = i.candidate_id and x.client_id = i.client_id and x.id <> i.id
         and coalesce(x.backfilled, false) and x.interview_status not in ('Cancelled', 'Date Pending', 'Rescheduled')
         and (x.tool_drive_member_id is not null or coalesce(btrim(x.tool_drive), '') <> '')
         and x.round <> 'Loop' and x.round_rank < i.round_rank
       order by x.round_rank desc, x.id limit 1;
    end if;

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
        -- (2026-12-13) a round in between that is on record as Backfilled with a Tool Drive person (for example
        -- a November round added later): its person gets the step into the next round, not "Record missing"
        if k > p.round_rank then
          select x.* into bx from interviews x
           where x.candidate_id = i.candidate_id and x.client_id = i.client_id and x.round = 'Round ' || k
             and coalesce(x.backfilled, false) and x.interview_status not in ('Cancelled', 'Date Pending', 'Rescheduled')
             and (x.tool_drive_member_id is not null or coalesce(btrim(x.tool_drive), '') <> '')
           order by x.id limit 1;
          if found then
            bwho := coalesce((select tm.name from team_members tm where tm.id = bx.tool_drive_member_id), public.tm_canon(bx.tool_drive));
            who := bwho;
            ok_k := (bx.tool_drive_member_id is not null or public.is_team_name(bwho))
                    and bx.placement_status is distinct from 'Placed'
                    and not exists (select 1 from closers c2 where c2.candidate_id = i.candidate_id and c2.client_id = i.client_id
                                                            and c2.round_placed = bx.round);
          end if;
        end if;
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

-- ---------- 2. Recalculate the calls of candidates with a Backfilled round that has a Tool Drive person ----------
create temp table if not exists inc_bf_out (change text, candidate text, client text, incentive text, recipient text,
                                               amount numeric, event_date date, before text);
truncate inc_bf_out;

do $fix$
declare
  apply_changes constant boolean := true;       -- false = preview only; true = save the changes
  res jsonb; skipped jsonb := '[]'::jsonb;
  r record;
begin
  begin
    create temp table inc_bf_snap on commit drop as
      select id, candidate_id, client_id, round_label, incentive_type, recipient_name, recipient_member_id, amount, event_date
        from incentives;

    for r in select y.id, y.candidate_id, y.client_id from interviews y
               where exists (select 1 from interviews b where b.candidate_id = y.candidate_id and b.client_id = y.client_id
                               and coalesce(b.backfilled, false)
                               and (b.tool_drive_member_id is not null or coalesce(btrim(b.tool_drive), '') <> ''))
               order by y.sort_key nulls last, y.id loop
      begin
        perform public.generate_incentives(r.id);
      exception when sqlstate 'P0001' then      -- a closed month: left as it is
        skipped := skipped || jsonb_build_object('candidate_id', r.candidate_id, 'client_id', r.client_id, 'why', sqlerrm);
      end;
    end loop;

    select coalesce(jsonb_agg(d), '[]'::jsonb) into res from (
      select 'added' as change, n.candidate_id, n.client_id, n.round_label || ' · ' || n.incentive_type as inc,
             n.recipient_name as who, n.amount, n.event_date, null::text as before
        from incentives n where not exists (select 1 from inc_bf_snap s where s.id = n.id)
      union all
      select 'removed', s.candidate_id, s.client_id, s.round_label || ' · ' || s.incentive_type, s.recipient_name, s.amount, s.event_date, null
        from inc_bf_snap s where not exists (select 1 from incentives n where n.id = s.id)
      union all
      select 'changed', n.candidate_id, n.client_id, n.round_label || ' · ' || n.incentive_type, n.recipient_name, n.amount, n.event_date,
             concat_ws(' · ', case when s.recipient_name is distinct from n.recipient_name then 'recipient was “' || coalesce(s.recipient_name, '') || '”' end,
                       case when s.event_date is distinct from n.event_date then 'date was ' || s.event_date end,
                       case when s.amount is distinct from n.amount then 'amount was ' || s.amount end)
        from incentives n join inc_bf_snap s on s.id = n.id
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

  insert into inc_bf_out
  select (case when apply_changes or e->>'change' like 'skipped%' or e->>'change' like 'needs a look%' then '' else 'WOULD BE ' end) || (e->>'change'), cd.name, cl.name, e->>'inc', e->>'who',
         (e->>'amount')::numeric, (e->>'event_date')::date, e->>'before'
    from jsonb_array_elements(res) e
    left join candidates cd on cd.id = (e->>'candidate_id')::bigint
    left join clients cl on cl.id = (e->>'client_id')::bigint;
  if not exists (select 1 from inc_bf_out) then
    insert into inc_bf_out (change) values ('nothing to change');
  end if;
end $fix$;

notify pgrst, 'reload schema';

-- Result: every incentive added / removed / changed (or that would be, in the preview)
select change, candidate, client, incentive, recipient, amount, event_date, before
  from inc_bf_out order by change, event_date, candidate;
