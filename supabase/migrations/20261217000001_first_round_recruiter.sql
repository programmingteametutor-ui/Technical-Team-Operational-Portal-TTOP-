-- =====================================================================
-- 1st rounds are Recruiter calls unless they are technical (2026-12-17)
--
-- A new call got the type "Technical" by default, so every 1st round showed as technical.
-- From now on a 1st round (Round 1) is technical when EITHER is true:
--   * its notes or call type say technical / coding / developer (also: code, system design, programming,
--     tech round, HackerRank, Codility, LeetCode), whatever its length. The job title is not used: "Java
--     Developer" alone is not a technical call. Paste & Import keeps the extra words of a line (like
--     "technical coding") in the notes.
--   * it is longer than 60 minutes (exactly 60 minutes alone is not technical).
-- Every other 1st round is a Recruiter call: type "Recruiter", not marked technical.
-- Round 2 and above are not changed. A 1st round that a person marked technical in TTOP stays technical.
-- The rule runs when a call is added and when its round, duration, notes or type change.
-- Open 1st rounds already in the portal (not Completed) are fixed now; the result shows how many.
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.r1_technical(p_notes text, p_call_type text, p_minutes int) returns boolean
language sql immutable as $$
  select coalesce(p_minutes, 60) > 60
     or concat_ws(' ', p_notes, p_call_type) ~* '\mtechnical\M|\mtech\s*(round|call|interview|screen)|coding|\mcode\M|developer|system\s*design|programming|hacker\s*rank|codility|leet\s*code' $$;

create or replace function public.trg_interviews_r1_type() returns trigger
language plpgsql as $$
declare
  auto constant text := 'Auto (1st round rule)';
  by_person boolean := new.is_technical and coalesce(new.marked_technical_by, '') not in ('', auto, 'Google Doc');
  tech boolean;
begin
  if new.round is distinct from 'Round 1' then return new; end if;
  tech := public.r1_technical(new.notes, new.call_type, new.duration_minutes);
  if tech or by_person then
    if new.interview_type = 'Recruiter' then new.interview_type := 'Technical'; end if;
    if not new.is_technical then
      new.is_technical := true; new.marked_technical_by := auto; new.marked_technical_at := now();
    end if;
  else
    if new.interview_type in ('Technical', 'Coding', 'System Design') then new.interview_type := 'Recruiter'; end if;
    if new.is_technical then
      new.is_technical := false; new.marked_technical_by := null; new.marked_technical_at := null;
    end if;
  end if;
  return new;
end $$;
revoke all on function public.trg_interviews_r1_type() from public, anon, authenticated;

drop trigger if exists t_interviews_r1_type on public.interviews;
create trigger t_interviews_r1_type before insert or update of round, duration_minutes, notes, call_type, interview_type
  on public.interviews for each row execute function public.trg_interviews_r1_type();

-- Coordinator alert card "Needs a Technical POC": Round 2 and above, or a technical 1st round (same as 20261214000007 otherwise)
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
       and (round is distinct from 'Round 1' or tech or coalesce(type, '') ~* 'technical' or coalesce(dur, 0) > 60)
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

-- fix the open 1st rounds already in the portal
create temp table if not exists r1_fix (id bigint, was_type text, was_tech boolean);
truncate r1_fix;
insert into r1_fix select id, interview_type, is_technical from public.interviews
 where round = 'Round 1' and interview_status is distinct from 'Completed';
select set_config('app.co_note', '1st round rule: technical when the notes say so or longer than 60 minutes, else Recruiter', false);
update public.interviews i set round = i.round from r1_fix f where f.id = i.id;   -- runs the rule above
select set_config('app.co_note', '', false);

notify pgrst, 'reload schema';

select count(*) filter (where i.interview_type = 'Recruiter' and f.was_type <> 'Recruiter') as "now Recruiter",
       count(*) filter (where i.is_technical and not f.was_tech)                         as "now technical",
       count(*) filter (where not i.is_technical and f.was_tech)                         as "no longer technical",
       count(*) filter (where i.is_technical)                                            as "open 1st rounds technical",
       count(*)                                                                          as "open 1st rounds"
  from r1_fix f join public.interviews i on i.id = f.id;
