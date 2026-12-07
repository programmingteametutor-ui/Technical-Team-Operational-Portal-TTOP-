-- =====================================================================
-- Round progression incentive: its date follows the interview date (2026-12-08)
--
-- Problem: the incentive took the interview's date only when it was first made. When the
-- interview's date was corrected later (for example a call first saved on 7 Dec, then fixed to
-- 17 Nov), the incentive kept the old date, so it showed in the wrong place and the wrong month.
-- Example: a Round 1 -> Round 2 incentive dated 7 Dec while the Round 2 call is on 17 Nov.
--
-- 1. From now on, recalculation also moves the date of an unpaid round progression incentive to
--    its interview's date (same rule as the Tool Drive name: paid incentives, edits waiting for
--    approval and incentives an admin reviewed are never changed).
-- 2. Existing ones with a wrong date are corrected.
--
-- PREVIEW FIRST: as it is, step 2 changes nothing - it lists what WOULD change. Look at the
-- result, then change false to true on the line that starts with  apply_changes  and run again.
-- Step 1 (the rule) is saved in both runs. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

-- ---------- 1. The rule (same as 20261205000004, plus the date) ----------
create or replace function public.generate_incentives(p_interview bigint) returns void
language plpgsql security definer set search_path = public as $$
declare i interviews%rowtype; p interviews%rowtype; ptd text; lbl text; ok boolean; dated boolean;
begin
  select * into i from interviews where id = p_interview;
  if not found or i.interview_status in ('Cancelled','Date Pending') or i.round = 'Loop'
     or i.interview_date is null then return; end if;

  select * into p from interviews x
   where x.candidate_id = i.candidate_id and x.client_id = i.client_id and x.id <> i.id
     and x.interview_status not in ('Cancelled','Date Pending') and x.interview_date is not null
     and x.round <> 'Loop' and x.round_rank < i.round_rank
   order by x.round_rank desc, x.sort_key desc limit 1;

  if found then
    -- the previous round's Tool Drive: the person the interview is linked to, else the name matched to a member
    ptd := coalesce((select tm.name from team_members tm where tm.id = p.tool_drive_member_id), public.tm_canon(p.tool_drive));
    ok := ptd = '' or p.tool_drive_member_id is not null or public.is_team_name(ptd);
    lbl := p.round || ' → ' || i.round;
    -- the date (and link) come from the first live call of this round: never a Rescheduled one
    -- (it keeps its old date), and with two calls of the same round the earlier one, so they do not flip
    dated := i.interview_status <> 'Rescheduled' and not exists (
      select 1 from interviews y where y.candidate_id = i.candidate_id and y.client_id = i.client_id and y.id <> i.id
         and y.round = i.round and y.interview_status not in ('Cancelled','Date Pending','Rescheduled')
         and y.interview_date is not null and (y.sort_key, y.id) < (i.sort_key, i.id));
    if ok then
      insert into incentives (candidate_id, client_id, interview_id, round_label, incentive_type, recipient_name, amount, event_date)
      values (i.candidate_id, i.client_id, i.id, lbl, 'Round progression (previous Tool Drive)', ptd,
              case when i.round_rank = 2 then 100 else 500 end, i.interview_date)
      on conflict (candidate_id, client_id, round_label, incentive_type)
      do update set recipient_name = excluded.recipient_name,
                    event_date   = case when dated then excluded.event_date   else incentives.event_date end,
                    interview_id = case when dated then excluded.interview_id else incentives.interview_id end
         where incentives.status = 'Pending' and incentives.approval_status <> 'Pending Approval'
           and incentives.reviewed_by is null
           and (incentives.recipient_name is distinct from excluded.recipient_name
             or (dated and (incentives.event_date is distinct from excluded.event_date
                         or incentives.interview_id is distinct from excluded.interview_id)));
    else
      delete from incentives
       where candidate_id = i.candidate_id and client_id = i.client_id and round_label = lbl
         and incentive_type = 'Round progression (previous Tool Drive)'
         and status = 'Pending' and approval_status <> 'Pending Approval' and reviewed_by is null;
    end if;
  end if;

  -- any round marked Placed
  if i.placement_status = 'Placed' then
    perform public._placement_incentives(i.candidate_id, i.client_id,
      coalesce((select tm.name from team_members tm where tm.id = i.tool_drive_member_id), i.tool_drive), i.interview_date, i.id, false);
    if not exists (select 1 from closers k where k.candidate_id = i.candidate_id and k.client_id = i.client_id) then
      update incentives set closer_check = 'Waiting for closer list'
       where candidate_id = i.candidate_id and client_id = i.client_id
         and incentive_type like 'Final + Placed%' and status = 'Pending' and closer_check is null;
    end if;
  end if;
end $$;

-- ---------- 2. Correct the dates of existing ones (preview unless apply_changes = true) ----------
create temp table if not exists inc_date_out (change text, candidate text, client text, incentive text, recipient text,
                                              amount numeric, event_date date, date_was date);
truncate inc_date_out;

do $fix$
declare
  apply_changes constant boolean := false;      -- false = preview only; true = save the changes
begin
  insert into inc_date_out
  select case when apply_changes then 'date corrected' else 'WOULD correct date' end,
         cd.name, cl.name, x.round_label || ' · ' || x.incentive_type, x.recipient_name, x.amount, i.interview_date, x.event_date
    from incentives x
    join interviews i on i.id = x.interview_id
    left join candidates cd on cd.id = x.candidate_id
    left join clients cl on cl.id = x.client_id
   where x.incentive_type = 'Round progression (previous Tool Drive)'
     and x.status = 'Pending' and x.approval_status <> 'Pending Approval' and x.reviewed_by is null
     and i.interview_status <> 'Rescheduled'
     and i.interview_date is not null and x.event_date is distinct from i.interview_date;

  if apply_changes then
    update incentives x set event_date = i.interview_date
      from interviews i
     where i.id = x.interview_id and x.incentive_type = 'Round progression (previous Tool Drive)'
       and x.status = 'Pending' and x.approval_status <> 'Pending Approval' and x.reviewed_by is null
       and i.interview_status <> 'Rescheduled'
       and i.interview_date is not null and x.event_date is distinct from i.interview_date;
  end if;

  if not exists (select 1 from inc_date_out) then
    insert into inc_date_out (change) values ('nothing to change');
  end if;
end $fix$;

notify pgrst, 'reload schema';

-- Result: every round progression incentive whose date is (or would be) moved to its interview's date
select change, candidate, client, incentive, recipient, amount, event_date, date_was
  from inc_date_out order by event_date, candidate;
