-- =====================================================================
-- Coordinator Portal: a second list of the same day ADDS to the first (2026-12-22)
--
-- Before, saving a list in Interviews > Paste & Import made it "the day": the other Scheduled calls of that
-- date were moved to Date Pending. So a 10 AM list of 30 calls and a 3 PM list of 5 extra calls left only
-- the 5. From now on:
--   * saving a list never moves or removes the day's other calls (co_keep_list_day only records that the
--     Coordinator owns the day, so the Google Doc sync still leaves it alone);
--   * a call already in the portal is skipped and listed as "already added" (as before);
--   * the day's Tool Drive list keeps its earlier lines and gets the new ones added after them.
-- Calls of the last 2 days that an earlier list moved to Date Pending get their date and time back,
-- unless the same call (candidate, client, round, date) is already there. The result lists them.
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.co_keep_list_day(p_date date, p_keep bigint[], p_apply boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.co_require();
  if p_date is null then raise exception 'Missing date'; end if;
  -- the day is the Coordinator's: the Google Doc sync does not add or change its calls. Nothing is moved.
  insert into co_list_days (day, by) values (p_date, public.co_actor())
  on conflict (day) do update set by = excluded.by, at = now();
  return jsonb_build_object('calls', '[]'::jsonb, 'moved', 0);
end $$;
revoke all on function public.co_keep_list_day(date, bigint[], boolean) from public, anon;
grant execute on function public.co_keep_list_day(date, bigint[], boolean) to authenticated;

-- the day's Tool Drive list: earlier lines stay, new lines are added after them (a line already there,
-- same call or same team and text, is not added twice)
create or replace function public.co_save_td_list(p_day date, p_lines jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare old jsonb; L jsonb; add_ jsonb;
begin
  perform public.co_require();
  if p_day is null then raise exception 'Missing date'; end if;
  if jsonb_typeof(coalesce(p_lines, 'null'::jsonb)) <> 'array' then raise exception 'The list must be an array'; end if;
  select coalesce(lines, '[]'::jsonb) into old from co_td_lists where day = p_day;
  old := coalesce(old, '[]'::jsonb);
  select coalesce(jsonb_agg(jsonb_build_object(
           'team', left(coalesce(e ->> 'team', ''), 80), 'text', left(coalesce(e ->> 'text', ''), 500),
           'id', case when coalesce(e ->> 'id', '') ~ '^\d+$' then (e ->> 'id')::bigint end) order by o), '[]'::jsonb)
    into add_
    from jsonb_array_elements(p_lines) with ordinality as z(e, o)
   where not exists (select 1 from jsonb_array_elements(old) x
                      where (coalesce(e ->> 'id', '') ~ '^\d+$' and x ->> 'id' = e ->> 'id')
                         or (lower(btrim(x ->> 'text')) = lower(btrim(coalesce(e ->> 'text', '')))
                             and lower(coalesce(x ->> 'team', '')) = lower(coalesce(e ->> 'team', ''))));
  if jsonb_array_length(old) + jsonb_array_length(add_) > 600 then raise exception 'The list is too long'; end if;
  select coalesce(jsonb_agg(x || jsonb_build_object('n', o) order by o), '[]'::jsonb) into L
    from jsonb_array_elements(old || add_) with ordinality as z(x, o);
  insert into co_td_lists (day, lines, by) values (p_day, L, public.co_actor())
  on conflict (day) do update set lines = excluded.lines, by = excluded.by, at = now();
  return jsonb_build_object('ok', true, 'day', p_day, 'lines', jsonb_array_length(L), 'added', jsonb_array_length(add_));
end $$;
revoke all on function public.co_save_td_list(date, jsonb) from public, anon;
grant execute on function public.co_save_td_list(date, jsonb) to authenticated;

-- calls of the last 2 days that a later list moved to Date Pending: back to their date and time
create temp table if not exists co_list_back (id bigint, cid bigint, clid bigint, name text, client text, round text, day date, at time);
truncate co_list_back;
insert into co_list_back
select x.id, x.candidate_id, x.client_id, cd.name, cl.name, x.round,
       to_date(substring(x.notes from 'Not on the Coordinator list of (\d{2} \w{3} \d{4})'), 'DD Mon YYYY'),
       (substring(x.notes from '\(was (\d{2}:\d{2}), moved to Date Pending\)'))::time
  from public.interviews x
  join public.candidates cd on cd.id = x.candidate_id
  join public.clients cl on cl.id = x.client_id
 where x.interview_status = 'Date Pending' and 'off_list' = any(coalesce(x.co_flags, '{}'::text[]))
   and x.notes ~ 'Not on the Coordinator list of \d{2} \w{3} \d{4} \(was \d{2}:\d{2}, moved to Date Pending\)'
   and to_date(substring(x.notes from 'Not on the Coordinator list of (\d{2} \w{3} \d{4})'), 'DD Mon YYYY') >= current_date - 2;
delete from co_list_back b where exists (
  select 1 from public.interviews y
   where y.id <> b.id and y.candidate_id = b.cid and y.client_id = b.clid and y.round = b.round
     and y.interview_date = b.day and y.interview_status not in ('Rescheduled', 'Cancelled', 'Date Pending'));
delete from co_list_back b where exists (select 1 from co_list_back o
   where o.cid = b.cid and o.clid = b.clid and o.round = b.round and o.day = b.day and o.id < b.id);
select set_config('app.co_note', 'Back on its day: a later Coordinator list no longer moves the earlier calls', false);
update public.interviews x set
       interview_status = 'Scheduled', interview_date = b.day, interview_time = b.at,
       co_flags = array(select u from unnest(coalesce(x.co_flags, '{}'::text[])) u where u <> 'off_list'),
       notes = nullif(btrim(regexp_replace(regexp_replace(x.notes,
                 '( · )?Not on the Coordinator list of \d{2} \w{3} \d{4} \(was \d{2}:\d{2}, moved to Date Pending\)', '', 'g'),
                 '^ · ', '')), '')
  from co_list_back b where b.id = x.id;
select set_config('app.co_note', '', false);

notify pgrst, 'reload schema';

select b.day as "date", to_char(b.at, 'HH12:MI AM') as "time", b.name as candidate, b.client, b.round,
       'back on its day' as result
  from co_list_back b order by b.day, b.at;
