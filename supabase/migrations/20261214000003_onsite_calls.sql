-- =====================================================================
-- Onsite calls (2026-12-14)
--
-- interviews.onsite marks an onsite call: a line highlighted in the Google Doc (or one that says "on site").
--   * the Doc sync always brings these in: also on a day the Coordinator saved, also a 1st round, also with no
--     time yet (then Date Pending that keeps its date);
--   * the Coordinator's day list (Paste & Import > save) no longer moves them to Date Pending;
--   * TTOP > Onsite Calls lists them day by day.
-- Calls already in the portal: interview type "Onsite", or notes that say on site, are marked now.
-- Run after 20261214000002_alert_ack.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

alter table public.interviews add column if not exists onsite boolean not null default false;
update public.interviews set onsite = true
 where not onsite and (interview_type = 'Onsite' or notes ~* '\mon[ -]?site\M');
create index if not exists interviews_onsite on public.interviews (interview_date) where onsite;

-- the Coordinator's list of a day keeps onsite calls where they are
create or replace function public.co_keep_list_day(p_date date, p_keep bigint[], p_apply boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare L jsonb; n int;
begin
  perform public.co_require();
  if p_date is null then raise exception 'Missing date'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'name', cd.name, 'client', cl.name, 'round', x.round,
           'time', to_char(x.interview_time, 'HH24:MI'), 'td', coalesce(tm.name, x.tool_drive)) order by x.interview_time, x.id), '[]'::jsonb)
    into L
    from interviews x
    join candidates cd on cd.id = x.candidate_id
    join clients cl on cl.id = x.client_id
    left join team_members tm on tm.id = x.tool_drive_member_id
   where x.interview_date = p_date and x.interview_status = 'Scheduled' and not coalesce(x.backfilled, false)
     and not coalesce(x.onsite, false)                                  -- onsite calls stay (2026-12-14)
     and not (x.id = any(coalesce(p_keep, '{}'::bigint[])));
  if not coalesce(p_apply, false) then return jsonb_build_object('calls', L, 'moved', 0); end if;

  update interviews x set
         interview_status = 'Date Pending', interview_date = null, interview_time = null,
         co_flags = array(select distinct u from unnest(coalesce(x.co_flags, '{}'::text[]) || array['off_list']) u),
         notes = nullif(btrim(concat_ws(' · ', nullif(btrim(x.notes), ''),
                   'Not on the Coordinator list of ' || to_char(p_date, 'DD Mon YYYY') || ' (was ' || to_char(x.interview_time, 'HH24:MI') || ', moved to Date Pending)')), '')
   where x.id in (select (e ->> 'id')::bigint from jsonb_array_elements(L) e);
  get diagnostics n = row_count;
  insert into co_list_days (day, by) values (p_date, public.co_actor())
  on conflict (day) do update set by = excluded.by, at = now();
  if n > 0 then
    insert into activity_log (actor_email, action, entity)
    values (public.co_actor(), format('Coordinator: list of %s saved, %s other call(s) moved to Date Pending: %s', p_date, n,
            (select string_agg(e ->> 'name' || ' (' || (e ->> 'client') || ' ' || coalesce(e ->> 'time', '') || ')', ', ') from jsonb_array_elements(L) e)), 'interviews');
  end if;
  return jsonb_build_object('calls', L, 'moved', n);
end $$;
revoke all on function public.co_keep_list_day(date, bigint[], boolean) from public, anon;
grant execute on function public.co_keep_list_day(date, bigint[], boolean) to authenticated;

-- onsite calls moved to Date Pending by an earlier Coordinator list get their date and time back
update public.interviews x set
       interview_status = 'Scheduled',
       interview_date = to_date(substring(x.notes from 'Not on the Coordinator list of (\d{2} \w{3} \d{4})'), 'DD Mon YYYY'),
       interview_time = (substring(x.notes from '\(was (\d{2}:\d{2}), moved to Date Pending\)'))::time,
       co_flags = array(select u from unnest(coalesce(x.co_flags, '{}'::text[])) u where u <> 'off_list')
 where x.onsite and x.interview_status = 'Date Pending' and 'off_list' = any(coalesce(x.co_flags, '{}'::text[]))
   and x.notes ~ 'Not on the Coordinator list of \d{2} \w{3} \d{4} \(was \d{2}:\d{2}, moved to Date Pending\)'
   and to_date(substring(x.notes from 'Not on the Coordinator list of (\d{2} \w{3} \d{4})'), 'DD Mon YYYY') >= current_date - 1;

notify pgrst, 'reload schema';
