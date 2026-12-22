-- =====================================================================
-- Coordinator Portal: a day keeps only the calls the Coordinator added (2026-12-22)
--
-- Every call the Coordinator saves (Paste & Import, Add interview, an edit in the Coordinator Portal) is
-- marked as the Coordinator's (interviews.co_added). When the Coordinator saves a list for a day:
--   * all the Coordinator's calls of that day stay: a 3 PM list adds to the 10 AM list;
--   * every other Scheduled call of that day (Google Doc sync, Coverage Desk, TTOP) is moved to
--     Date Pending, as before (flag off_list, with a note). Onsite and Backfilled calls stay.
-- Calls already in the portal are marked from their history: added or changed by a Coordinator Portal
-- user, or linked to a line of a Coordinator Tool Drive list.
-- The days the Coordinator has already saved, from today on, are cleaned now. The result lists the calls
-- moved to Date Pending.
-- Run after 20261222000001_coordinator_lists_add.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

alter table public.interviews add column if not exists co_added boolean not null default false;

-- a call added or changed by a Coordinator Portal user is the Coordinator's
create or replace function public.trg_interviews_co_added() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not new.co_added and coalesce(current_setting('app.co_moving', true), '') <> 'on' and public.co_role() is not null then new.co_added := true; end if;
  return new;
end $$;
revoke all on function public.trg_interviews_co_added() from public, anon, authenticated;
drop trigger if exists t_interviews_co_added on public.interviews;
create trigger t_interviews_co_added before insert or update on public.interviews
  for each row execute function public.trg_interviews_co_added();

-- the calls already in the portal
update public.interviews x set co_added = true
 where not x.co_added and (
       exists (select 1 from public.audit_log a join public.app_users u on lower(u.email) = lower(a.actor)
                where a.entity = 'interviews' and a.entity_id = x.id
                  and (u.role = 'super_admin' or 'coordinator' = any(u.portals)))
    or exists (select 1 from public.co_td_lists t, jsonb_array_elements(t.lines) e
                where e ->> 'id' = x.id::text));

-- saving a list: the calls of this list are the Coordinator's; with p_apply, the day's other Scheduled
-- calls that the Coordinator did not add go to Date Pending
create or replace function public.co_keep_list_day(p_date date, p_keep bigint[], p_apply boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare L jsonb := '[]'::jsonb; c record; n int := 0; skipped int := 0;
begin
  perform public.co_require();
  if p_date is null then raise exception 'Missing date'; end if;
  update interviews set co_added = true where id = any(coalesce(p_keep, '{}'::bigint[])) and not co_added;
  insert into co_list_days (day, by) values (p_date, public.co_actor())
  on conflict (day) do update set by = excluded.by, at = now();
  perform set_config('app.co_moving', 'on', true);   -- a call moved to Date Pending is not marked as the Coordinator's
  for c in select x.id, cd.name, cl.name as client, x.round, to_char(x.interview_time, 'HH24:MI') as at, coalesce(tm.name, x.tool_drive) as td
             from interviews x
             join candidates cd on cd.id = x.candidate_id
             join clients cl on cl.id = x.client_id
             left join team_members tm on tm.id = x.tool_drive_member_id
            where x.interview_date = p_date and x.interview_status = 'Scheduled'
              and not x.co_added and not coalesce(x.backfilled, false) and not coalesce(x.onsite, false)
              and not (x.id = any(coalesce(p_keep, '{}'::bigint[])))
            order by x.interview_time, x.id loop
    if coalesce(p_apply, false) then
      begin
        update interviews x set
               interview_status = 'Date Pending', interview_date = null, interview_time = null,
               co_flags = array(select distinct u from unnest(coalesce(x.co_flags, '{}'::text[]) || array['off_list']) u),
               notes = nullif(btrim(concat_ws(' · ', nullif(btrim(x.notes), ''),
                         'Not on the Coordinator list of ' || to_char(p_date, 'DD Mon YYYY') || ' (was ' || c.at || ', moved to Date Pending)')), '')
         where x.id = c.id;
        n := n + 1;
      exception when unique_violation then
        skipped := skipped + 1;   -- the same call is already Date Pending: this copy stays on the day
        continue;
      end;
    end if;
    L := L || jsonb_build_object('id', c.id, 'name', c.name, 'client', c.client, 'round', c.round, 'time', c.at, 'td', c.td);
  end loop;
  perform set_config('app.co_moving', '', true);
  if n > 0 then
    insert into activity_log (actor_email, action, entity)
    values (public.co_actor(), format('Coordinator: list of %s saved, %s call(s) not added by the Coordinator moved to Date Pending: %s', p_date, n,
            (select string_agg(e ->> 'name' || ' (' || (e ->> 'client') || ' ' || coalesce(e ->> 'time', '') || ')', ', ') from jsonb_array_elements(L) e)), 'interviews');
  end if;
  return jsonb_build_object('calls', L, 'moved', n, 'skipped', skipped);
end $$;
revoke all on function public.co_keep_list_day(date, bigint[], boolean) from public, anon;
grant execute on function public.co_keep_list_day(date, bigint[], boolean) to authenticated;

-- clean the Coordinator's days from today on, now
create temp table if not exists co_keep_moved (day date, at text, name text, client text, round text);
truncate co_keep_moved;
select set_config('app.co_note', 'Not added by the Coordinator: moved to Date Pending', false);
do $k$
declare d date; c record;
begin
  for d in select day from co_list_days where day >= current_date order by day loop
    for c in select x.id, cd.name, cl.name as client, x.round, to_char(x.interview_time, 'HH24:MI') as at
               from interviews x join candidates cd on cd.id = x.candidate_id join clients cl on cl.id = x.client_id
              where x.interview_date = d and x.interview_status = 'Scheduled'
                and not x.co_added and not coalesce(x.backfilled, false) and not coalesce(x.onsite, false) loop
      begin
        update interviews x set
               interview_status = 'Date Pending', interview_date = null, interview_time = null,
               co_flags = array(select distinct u from unnest(coalesce(x.co_flags, '{}'::text[]) || array['off_list']) u),
               notes = nullif(btrim(concat_ws(' · ', nullif(btrim(x.notes), ''),
                         'Not on the Coordinator list of ' || to_char(d, 'DD Mon YYYY') || ' (was ' || c.at || ', moved to Date Pending)')), '')
         where x.id = c.id;
        insert into co_keep_moved values (d, c.at, c.name, c.client, c.round);
      exception when unique_violation then null;
      end;
    end loop;
  end loop;
end $k$;
select set_config('app.co_note', '', false);

notify pgrst, 'reload schema';

select day as "date", at as "was at", name as candidate, client, round, 'moved to Date Pending' as result
  from co_keep_moved order by day, at;
