-- =====================================================================
-- Coordinator Portal: the day's Tool Drive list, as pasted (2026-12-11)
--
-- Saving a day in Interviews > Paste & Import also keeps that day's Tool Drive list exactly as pasted: its lines in
-- their order, the team heading each line is under, and the call each line was saved as. The list is fixed: the
-- Coordinator day list and the Call Pilots Calls page show each call with its list line on the left, in the list's
-- order. Saving the day again replaces its list.
-- Run after 20261209000012_coordinator_list_day.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create table if not exists public.co_td_lists (
  day date primary key,
  lines jsonb not null default '[]'::jsonb,    -- [{ n, team, text, id }] in the pasted order; id: the call, null when none was saved
  by text,
  at timestamptz not null default now()
);
alter table public.co_td_lists enable row level security;
revoke all on public.co_td_lists from anon, authenticated;

create or replace function public.co_save_td_list(p_day date, p_lines jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare L jsonb;
begin
  perform public.co_require();
  if p_day is null then raise exception 'Missing date'; end if;
  if jsonb_typeof(coalesce(p_lines, 'null'::jsonb)) <> 'array' then raise exception 'The list must be an array'; end if;
  if jsonb_array_length(p_lines) > 600 then raise exception 'The list is too long'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'n', o, 'team', left(coalesce(e ->> 'team', ''), 80), 'text', left(coalesce(e ->> 'text', ''), 500),
           'id', case when coalesce(e ->> 'id', '') ~ '^\d+$' then (e ->> 'id')::bigint end) order by o), '[]'::jsonb)
    into L from jsonb_array_elements(p_lines) with ordinality as z(e, o);
  insert into co_td_lists (day, lines, by) values (p_day, L, public.co_actor())
  on conflict (day) do update set lines = excluded.lines, by = excluded.by, at = now();
  return jsonb_build_object('ok', true, 'day', p_day, 'lines', jsonb_array_length(L));
end $$;
revoke all on function public.co_save_td_list(date, jsonb) from public, anon;
grant execute on function public.co_save_td_list(date, jsonb) to authenticated;

-- the lists of a few days (from .. to, at most 62 days)
create or replace function public.co_td_lists(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return (select coalesce(jsonb_agg(jsonb_build_object('day', day, 'lines', lines) order by day), '[]'::jsonb)
            from co_td_lists where day between p_from and least(coalesce(p_to, p_from), p_from + 62));
end $$;
revoke all on function public.co_td_lists(date, date) from public, anon;
grant execute on function public.co_td_lists(date, date) to authenticated;

-- the same for Call Pilots (Calls page)
create or replace function public.cp_td_lists(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.cp_require();
  return (select coalesce(jsonb_agg(jsonb_build_object('day', day, 'lines', lines) order by day), '[]'::jsonb)
            from co_td_lists where day between p_from and least(coalesce(p_to, p_from), p_from + 62));
end $$;
revoke all on function public.cp_td_lists(date, date) from public, anon;
grant execute on function public.cp_td_lists(date, date) to authenticated;

notify pgrst, 'reload schema';
select 'Coordinator: Tool Drive list kept as pasted' as result;
