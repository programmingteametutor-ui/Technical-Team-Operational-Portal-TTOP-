-- =====================================================================
-- Coordinator Portal: the Coordinator's list is the day (2026-12-11)
--
-- When a day's list is saved in Interviews > Paste & Import, the calls of that day are the ones on the list.
-- Any other Scheduled call of that date (added from Coverage Desk, the TTOP Google Doc, or by hand) is moved
-- to Date Pending: date and time cleared, flag off_list, a note "Not on the Coordinator list of …".
-- Nothing is deleted. The call can get a date again from the Coordinator (edit window or a later import).
--
-- The day is then the Coordinator's (table co_list_days): the Coverage Desk sync and the TTOP Google Doc sync
-- no longer add or change calls of that date, so the copies do not come back.
-- Run after 20261209000011_coordinator_delete_interview.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create table if not exists public.co_list_days (
  day date primary key,
  by text,
  at timestamptz not null default now()
);
alter table public.co_list_days enable row level security;
revoke all on public.co_list_days from anon, authenticated;

/**
 * p_date: the list's day; p_keep: the calls on the list (the ids co_save_interviews returned).
 * p_apply false: only lists the other Scheduled calls of that date. true: moves them to Date Pending and
 * marks the day as the Coordinator's.
 */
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

notify pgrst, 'reload schema';
select 'Coordinator: list day keeps only its calls' as result;
