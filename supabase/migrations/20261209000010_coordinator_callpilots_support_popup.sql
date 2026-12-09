-- =====================================================================
-- "Support needed" popup for the other team (2026-12-09)
--
-- When one Call Pilots team marks a call "Support needed" (Assign Interviews > Support needed, or the
-- Coordinator's import flag "Support needed"), the OTHER team is asked to help:
--   * Call Pilots: a popup for the admins of the other team (HYD asks -> Pradeep Anna admins, and the
--     other way round). They can pick one of their people for the call ("Take this call") or press "Seen".
--   * Coordinator Portal: the same popup for coordinators (information; a coordinator who is in a Call
--     Pilots team sees only the other team's requests).
--   * Super admins get no popup.
-- A request is open while the call is Scheduled, today or later, with no Tool Drive person. "Seen" is
-- remembered per person (support_seen); taking the call closes it for everyone.
-- Run after 20261209000009_coordinator_round_own.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create table if not exists public.support_seen (
  email text not null,
  interview_id bigint not null references public.interviews(id) on delete cascade,
  seen_at timestamptz not null default now(),
  primary key (email, interview_id)
);
alter table public.support_seen enable row level security;
revoke all on public.support_seen from public, anon, authenticated;

-- The team that asked for support on a call (null when the call is not an open support request)
create or replace function public.support_team(p_tool_drive text, p_member bigint, p_call_team text, p_flags text[])
returns text language sql immutable as $$
  select case when p_member is not null then null
    else coalesce(
      case when p_tool_drive like '% Team · Support needed' then nullif(btrim(left(p_tool_drive, length(p_tool_drive) - length(' Team · Support needed'))), '') end,
      case when 'support_needed' = any(coalesce(p_flags, '{}'::text[])) then nullif(btrim(p_call_team), '') end) end $$;

-- Open requests that the given teams should help with (empty teams = every request)
create or replace function public._support_open(p_teams text[], p_email text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', q.id, 'team', q.team, 'date', q.interview_date, 'time', to_char(q.interview_time, 'HH24:MI'),
           'candidate', cd.name, 'client', cl.name, 'round', q.round, 'role', q.role, 'type', q.call_type,
           'location', nullif(btrim(cd.location), ''),
           'seen', exists (select 1 from support_seen s where s.email = p_email and s.interview_id = q.id),
           'busy', coalesce((select jsonb_agg(distinct x.tool_drive_member_id) from interviews x
                              where x.id <> q.id and x.tool_drive_member_id is not null and x.interview_date = q.interview_date
                                and x.interview_time = q.interview_time and x.interview_status in ('Scheduled', 'Completed')), '[]'::jsonb))
           order by q.interview_date, q.interview_time, q.id), '[]'::jsonb)
    from (select i.*, public.support_team(i.tool_drive, i.tool_drive_member_id, i.call_team, i.co_flags) as team
            from interviews i
           where i.interview_status = 'Scheduled' and i.interview_date >= public.cp_list_today()
             and i.tool_drive_member_id is null) q
    join candidates cd on cd.id = q.candidate_id join clients cl on cl.id = q.client_id
   where q.team is not null and public.cp_is_cp_team(q.team)
     and (coalesce(cardinality(p_teams), 0) = 0 or exists (select 1 from unnest(p_teams) t where t <> q.team)) $$;

-- Call Pilots: requests for an admin of the other team (not for super admins)
create or replace function public.cp_support_requests()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare teams text[];
begin
  perform public.cp_require(true);
  if public.cp_is_super() then return '[]'::jsonb; end if;
  teams := array(select t from unnest(public.cp_my_teams()) t where public.cp_is_cp_team(t));
  if cardinality(teams) = 0 then return '[]'::jsonb; end if;
  return public._support_open(teams, public.cp_email());
end $$;

-- Coordinator Portal: requests for coordinators (not for super admins)
create or replace function public.co_support_requests()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare teams text[];
begin
  if public.co_require() = 'super_admin' then return '[]'::jsonb; end if;
  teams := array(select t from unnest(coalesce((select a.cp_teams from app_users a where a.email = public.cp_email()), '{}'::text[])) t
                  where public.cp_is_cp_team(t));
  return public._support_open(teams, public.cp_email());
end $$;

-- "Seen": do not show these requests in the popup again (for the caller only)
create or replace function public._support_seen(p_ids bigint[], p_email text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into support_seen (email, interview_id)
  select p_email, i.id from interviews i where i.id = any(coalesce(p_ids, '{}'::bigint[]))
  on conflict do nothing;
  get diagnostics n = row_count;
  return jsonb_build_object('seen', n);
end $$;
create or replace function public.cp_support_seen(p_ids bigint[])
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.cp_require(true);
  return public._support_seen(p_ids, public.cp_email());
end $$;
create or replace function public.co_support_seen(p_ids bigint[])
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.co_require();
  return public._support_seen(p_ids, public.cp_email());
end $$;

-- Call Pilots admin of the other team: put one of their people on the call
create or replace function public.cp_support_take(p_id bigint, p_member bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare i interviews%rowtype; asked text; mname text; mteam text; clash bigint;
begin
  perform public.cp_require(true);
  select * into i from interviews where id = p_id for update;
  if not found then raise exception 'Call not found'; end if;
  asked := public.support_team(i.tool_drive, i.tool_drive_member_id, i.call_team, i.co_flags);
  if asked is null or i.interview_status <> 'Scheduled' then
    raise exception 'This call does not need support any more (someone may have taken it)';
  end if;
  select name, call_pilot_team into mname, mteam from team_members where id = p_member;
  if mname is null then raise exception 'Choose a person'; end if;
  if not public.cp_member_in_scope(p_member) then
    raise exception 'You can only put a person of your own team on the call' using errcode = '42501';
  end if;
  select x.id into clash from interviews x
   where x.id <> i.id and x.tool_drive_member_id = p_member and x.interview_date = i.interview_date
     and x.interview_time = i.interview_time and x.interview_status in ('Scheduled', 'Completed') limit 1;
  update interviews
     set tool_drive = mname, tool_drive_member_id = p_member,
         co_flags = array_remove(coalesce(co_flags, '{}'::text[]), 'support_needed'),
         notes = nullif(btrim(concat_ws(' · ', nullif(btrim(notes), ''),
                   'Support from ' || coalesce(mteam || ' Team', 'another team') || ' (asked by ' || asked || ' Team)')), '')
   where id = i.id;
  insert into activity_log (actor_email, action, entity, entity_id)
  values (public.cp_email(), format('Call Pilots support: %s took the %s Team call on %s %s', mname, asked, i.interview_date,
                                    to_char(i.interview_time, 'HH24:MI')), 'interviews', i.id::text);
  return jsonb_build_object('ok', true, 'name', mname, 'clashWith', clash);
end $$;

do $g$
declare f text;
begin
  foreach f in array array['support_team(text,bigint,text,text[])', '_support_open(text[],text)', 'cp_support_requests()',
                           'co_support_requests()', '_support_seen(bigint[],text)', 'cp_support_seen(bigint[])', 'co_support_seen(bigint[])',
                           'cp_support_take(bigint,bigint)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
  end loop;
  -- _support_open / _support_seen take any teams / email, so only the wrappers may call them
  foreach f in array array['support_team(text,bigint,text,text[])', 'cp_support_requests()', 'co_support_requests()',
                           'cp_support_seen(bigint[])', 'co_support_seen(bigint[])', 'cp_support_take(bigint,bigint)'] loop
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
  revoke all on function public._support_open(text[], text), public._support_seen(bigint[], text) from authenticated;
end $g$;

notify pgrst, 'reload schema';
select 'Support needed popup ready' as result;
