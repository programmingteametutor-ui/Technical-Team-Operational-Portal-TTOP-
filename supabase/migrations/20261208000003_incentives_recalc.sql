-- =====================================================================
-- Missing / out-of-date round progression incentives: recalculate (2026-12-08)
--
-- Seen: a candidate with Round 1, 2 and 3 at the same client, every round driven by a team member,
-- had no "Round 2 -> Round 3" incentive, and the "Round 1 -> Round 2" one had no recipient.
-- Another candidate's "Round 1 -> Round 2" was missing. Their incentives were never recalculated
-- after the Tool Drive was set.
--
-- 1. The incentive recalculation now also runs when only the Tool Drive PERSON of an interview
--    changes (tool_drive_member_id), not only its Tool Drive text.
-- 2. Every interview and closer is recalculated with the current rules (20261205000004/5 and
--    20261208000002: the date follows the interview).
--
-- PREVIEW FIRST: as it is, step 2 changes nothing - it lists what WOULD change. Look at the
-- result, then change false to true on the line that starts with  apply_changes  and run again.
-- Paid incentives, edits waiting for approval and incentives an admin reviewed are never changed.
-- Run 20261208000002_incentive_date_follows_interview.sql before this file. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

set statement_timeout = 0;

-- ---------- 1. Recalculate when the Tool Drive person changes too ----------
drop trigger if exists t_int_incentives on public.interviews;
create trigger t_int_incentives
  after insert or update of candidate_id, client_id, round, interview_date, interview_time,
                            interview_status, placement_status, tool_drive, tool_drive_member_id
  on public.interviews for each row execute function public.trg_interview_incentives();

-- ---------- 2. Recalculate everything (preview unless apply_changes = true) ----------
create temp table if not exists inc_recalc_out (change text, candidate text, client text, incentive text, recipient text,
                                                amount numeric, event_date date, before text);
truncate inc_recalc_out;

do $fix$
declare
  apply_changes constant boolean := false;      -- false = preview only; true = save the changes
  res jsonb;
  r record;
begin
  begin
    create temp table inc_snap on commit drop as
      select id, candidate_id, client_id, round_label, incentive_type, recipient_name, recipient_member_id, amount, event_date
        from incentives;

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
        from incentives n where not exists (select 1 from inc_snap s where s.id = n.id)
      union all
      select 'removed', s.candidate_id, s.client_id, s.round_label || ' · ' || s.incentive_type, s.recipient_name, s.amount, s.event_date, null
        from inc_snap s where not exists (select 1 from incentives n where n.id = s.id)
      union all
      select 'changed', n.candidate_id, n.client_id, n.round_label || ' · ' || n.incentive_type, n.recipient_name, n.amount, n.event_date,
             concat_ws(' · ', case when s.recipient_name is distinct from n.recipient_name then 'recipient was “' || coalesce(s.recipient_name, '') || '”' end,
                       case when s.recipient_member_id is null and n.recipient_member_id is not null then 'was not linked to the person' end,
                       case when s.event_date is distinct from n.event_date then 'date was ' || s.event_date end,
                       case when s.amount is distinct from n.amount then 'amount was ' || s.amount end)
        from incentives n join inc_snap s on s.id = n.id
       where s.recipient_name is distinct from n.recipient_name or s.recipient_member_id is distinct from n.recipient_member_id
          or s.event_date is distinct from n.event_date or s.amount is distinct from n.amount) d;

    if not apply_changes then
      raise exception using errcode = 'P0001', message = 'preview';     -- undo everything in this block
    end if;
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'preview' then raise; end if;
  end;

  insert into inc_recalc_out
  select (case when apply_changes then '' else 'WOULD BE ' end) || (e->>'change'), cd.name, cl.name, e->>'inc', e->>'who',
         (e->>'amount')::numeric, (e->>'event_date')::date, e->>'before'
    from jsonb_array_elements(res) e
    left join candidates cd on cd.id = (e->>'candidate_id')::bigint
    left join clients cl on cl.id = (e->>'client_id')::bigint;
  if not exists (select 1 from inc_recalc_out) then
    insert into inc_recalc_out (change) values ('nothing to change');
  end if;
end $fix$;

notify pgrst, 'reload schema';

-- Result: every incentive added / removed / changed (or that would be, in the preview)
select change, candidate, client, incentive, recipient, amount, event_date, before
  from inc_recalc_out order by change, event_date, candidate;
