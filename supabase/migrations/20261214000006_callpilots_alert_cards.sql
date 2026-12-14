-- =====================================================================
-- Call Pilots: swipeable alert cards on every open for the Call Pilots coordinator (2026-12-14)
--
-- cp_alert_cards() gives the people in alert_roles (role 'callpilots') the same cards as their phone alerts:
--   rec   new candidates (last 3 days) with no Recruiter POC, with the HYD and Pradeep Anna people and how many
--         active candidates each one has (for the dropdown)
--   asg   today's calls that still need a Tool Drive (nobody and a Call Pilots team, or "HYD Team" / "Pradeep Anna Team")
--   sup   calls marked "Support needed" that have not started
-- Anyone else gets {"on": false} and sees no cards.
-- cp_set_recruiter_poc(candidate, member) sets the Recruiter POC from a card (same people only; HYD or Pradeep Anna).
-- Run after 20261213000004_notifications.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.cp_alert_on() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from alert_roles a where a.role = 'callpilots' and lower(btrim(a.email)) = lower(btrim(public.cp_email())))
$$;
revoke all on function public.cp_alert_on() from public, anon, authenticated;

create or replace function public.cp_alert_cards() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_day date := public.cp_list_today();
begin
  perform public.cp_require();
  if not public.cp_alert_on() then return jsonb_build_object('on', false); end if;
  return jsonb_build_object('on', true, 'day', v_day,
    'rec', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'loc', c.location, 'created', c.created_at) order by c.created_at desc)
             from candidates c where c.recruiter_poc_id is null and c.merged_into is null and coalesce(c.active, true)
              and c.created_at > now() - interval '3 days'), '[]'::jsonb),
    'recs', coalesce((select jsonb_agg(jsonb_build_object('id', tm.id, 'name', tm.name, 'team', tm.call_pilot_team,
               'n', (select count(*) from candidates c where c.recruiter_poc_id = tm.id and c.merged_into is null and coalesce(c.active, true)))
             order by tm.call_pilot_team, tm.name)
             from team_members tm where tm.call_pilot_team in ('HYD', 'Pradeep Anna')), '[]'::jsonb),
    'asg', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'cand', cd.name, 'client', cl.name, 'round', i.round, 'time', to_char(i.interview_time, 'HH24:MI'),
               'team', coalesce(nullif(btrim(i.call_team), ''), case when lower(btrim(i.tool_drive)) like 'hyd%' then 'HYD' else 'Pradeep Anna' end)) order by i.sort_key)
             from interviews i join candidates cd on cd.id = i.candidate_id join clients cl on cl.id = i.client_id
            where i.interview_date = v_day and i.interview_status = 'Scheduled' and not coalesce(i.backfilled, false)
              and coalesce(i.tool_drive, '') !~* 'support needed'
              and ((i.interview_date + i.interview_time) at time zone 'Asia/Kolkata')
                  + case when i.interview_time < time '06:00' then interval '1 day' else interval '0' end >= now()
              and ((coalesce(btrim(i.tool_drive), '') = '' and i.tool_drive_member_id is null and i.call_team in ('HYD', 'Pradeep Anna'))
                or (i.tool_drive ~* '\mteam\M' and (lower(btrim(i.tool_drive)) like 'hyd%' or lower(btrim(i.tool_drive)) like 'pradeep anna%')))), '[]'::jsonb),
    'sup', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'cand', cd.name, 'client', cl.name, 'round', i.round, 'role', i.role,
               'date', i.interview_date, 'time', to_char(i.interview_time, 'HH24:MI'), 'td', i.tool_drive) order by i.interview_date, i.sort_key)
             from interviews i join candidates cd on cd.id = i.candidate_id join clients cl on cl.id = i.client_id
            where i.interview_status = 'Scheduled' and i.tool_drive ~* 'support needed' and not coalesce(i.backfilled, false)
              and ((i.interview_date + i.interview_time) at time zone 'Asia/Kolkata')
                  + case when i.interview_time < time '06:00' then interval '1 day' else interval '0' end >= now()), '[]'::jsonb));
end $$;
revoke all on function public.cp_alert_cards() from public, anon;
grant execute on function public.cp_alert_cards() to authenticated;

create or replace function public.cp_set_recruiter_poc(p_cand bigint, p_member bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c candidates%rowtype; m team_members%rowtype;
begin
  perform public.cp_require();
  if not public.cp_alert_on() then raise exception 'Only the Call Pilots coordinator can set the Recruiter POC here' using errcode = '42501'; end if;
  select * into m from team_members where id = p_member and call_pilot_team in ('HYD', 'Pradeep Anna');
  if not found then raise exception 'The Recruiter POC must be a person of the HYD Team or the Pradeep Anna Team'; end if;
  select * into c from candidates where id = p_cand and merged_into is null for update;
  if not found then raise exception 'Candidate not found'; end if;
  if c.recruiter_poc_id is not null and c.recruiter_poc_id <> p_member then raise exception '% already has a Recruiter POC', c.name; end if;
  if c.recruiter_poc_id is distinct from p_member then
    perform set_config('app.co_note', 'Call Pilots alert card', true);
    update candidates set recruiter_poc_id = p_member where id = p_cand;
    perform set_config('app.co_note', '', true);
    insert into activity_log (actor_email, action, entity)
    values (public.cp_email(), format('Call Pilots: Recruiter POC %s for %s (alert card)', m.name, c.name), 'candidates');
  end if;
  return jsonb_build_object('candidate', c.name, 'rec', m.name);
end $$;
revoke all on function public.cp_set_recruiter_poc(bigint, bigint) from public, anon;
grant execute on function public.cp_set_recruiter_poc(bigint, bigint) to authenticated;

notify pgrst, 'reload schema';
