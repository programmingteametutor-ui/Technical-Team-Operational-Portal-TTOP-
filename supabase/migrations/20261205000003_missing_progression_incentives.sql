-- =====================================================================
-- Missing round-progression incentives + Tool Drives not linked to their person (2026-12-05)
--
-- Why: a round-progression incentive (Round 1 -> 2: Rs 100, later rounds: Rs 500) is made for the
-- Tool Drive of the previous round only when that name is one of our team members. Tool Drives
-- that joined the team list later (the roster, e.g. Bharat) had interviews whose next round was
-- added before they were in the list, so the incentive was skipped and never looked at again.
-- Some of those interviews also have the Tool Drive name but no link to the person.
--
-- This:
--   1. links every interview's Tool Drive name to its team member where the link is missing
--      (exact name, alias, or a first name only one person has: the usual rule);
--   2. links incentive recipients to their team member the same way;
--   3. creates the progression incentives that are missing, for next rounds on or after FROM_DATE
--      below (older months are listed, not created; change FROM_DATE to include them).
-- Nothing paid, approved or edited by hand is changed. Triggers are off for steps 1-2, so no other
-- incentive is recalculated. Safe to run again (the second run finds nothing to do).
-- Supabase > SQL Editor > New query > paste this whole file > Run. The result lists every change.
-- =====================================================================

begin;

create temp table if not exists fix_out (step text, candidate text, client text, detail text, amount numeric, event_date date);
truncate fix_out;

alter table public.interviews disable trigger user;
alter table public.incentives disable trigger user;

do $l$
declare n int;
begin
  -- 1. interviews: Tool Drive name -> person
  with m as (
    select i.id, public.cp_match_member(i.tool_drive) as mid from public.interviews i
     where i.tool_drive_member_id is null and coalesce(btrim(i.tool_drive), '') <> '')
  update public.interviews i set tool_drive_member_id = m.mid from m where m.id = i.id and m.mid is not null;
  get diagnostics n = row_count;
  insert into fix_out (step, detail) values ('1. interviews: Tool Drive linked to its person', n || ' interviews');
  insert into fix_out (step, detail)
  select '1b. Tool Drive names not in the team list (left as they are)', string_agg(t || ' (' || c || ')', ', ' order by c desc)
    from (select btrim(tool_drive) t, count(*) c from public.interviews
           where tool_drive_member_id is null and coalesce(btrim(tool_drive), '') <> ''
             and public.cp_placeholder_team(tool_drive) is null
           group by 1) z;

  -- 2. incentives: recipient name -> person
  with m as (
    select x.id, public.cp_match_member(x.recipient_name) as mid from public.incentives x
     where x.recipient_member_id is null and coalesce(btrim(x.recipient_name), '') <> '')
  update public.incentives x set recipient_member_id = m.mid from m where m.id = x.id and m.mid is not null;
  get diagnostics n = row_count;
  insert into fix_out (step, detail) values ('2. incentives: recipient linked to its person', n || ' incentives');
end $l$;

alter table public.interviews enable trigger user;
alter table public.incentives enable trigger user;

-- 3. missing progression incentives
do $f$
declare
  from_date constant date := date '2026-11-01';
  r record; before_max bigint;
begin
  select coalesce(max(id), 0) into before_max from public.incentives;
  for r in
    select i.id, i.interview_date, cd.name as cand, cl.name as client, p.round || ' → ' || i.round as lbl, btrim(p.tool_drive) as ptd
      from public.interviews i
      join public.candidates cd on cd.id = i.candidate_id
      join public.clients cl on cl.id = i.client_id
      cross join lateral (
        select x.* from public.interviews x
         where x.candidate_id = i.candidate_id and x.client_id = i.client_id and x.id <> i.id
           and x.interview_status not in ('Cancelled', 'Date Pending') and x.interview_date is not null
           and x.round <> 'Loop' and x.round_rank < i.round_rank
         order by x.round_rank desc, x.sort_key desc limit 1) p
     where i.interview_status not in ('Cancelled', 'Date Pending') and i.round <> 'Loop' and i.interview_date is not null
       and public.is_team_name(p.tool_drive)
       and not exists (select 1 from public.incentives z
                        where z.candidate_id = i.candidate_id and z.client_id = i.client_id
                          and z.round_label = p.round || ' → ' || i.round
                          and z.incentive_type = 'Round progression (previous Tool Drive)')
     order by i.interview_date
  loop
    if r.interview_date >= from_date then
      perform public.generate_incentives(r.id);
    else
      insert into fix_out values ('3b. missing, older than ' || from_date || ' (not created)', r.cand, r.client,
                                  r.lbl || ' · ' || r.ptd, null, r.interview_date);
    end if;
  end loop;

  insert into fix_out
  select '3a. incentive created', cd.name, cl.name, x.round_label || ' · ' || x.recipient_name, x.amount, x.event_date
    from public.incentives x
    join public.candidates cd on cd.id = x.candidate_id
    join public.clients cl on cl.id = x.client_id
   where x.id > before_max;
end $f$;

commit;

-- Result: every change (and what is still missing)
select step, candidate, client, detail, amount, event_date from fix_out order by step, event_date, candidate;
