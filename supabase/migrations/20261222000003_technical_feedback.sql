-- =====================================================================
-- TTOP: Technical feedback, kept apart from the normal feedback, and the Tool Drive developer's calls (2026-12-22)
--
-- * New column interviews.technical_feedback. When a call is marked Completed in TTOP, the feedback
--   asked for (stars, prep, note) is the TECHNICAL feedback and is saved here. The normal feedback
--   (interviews.feedback, written in Call Pilots) is a different field and is not changed.
-- * A developer set as the Tool Drive person of a call can change that call's status and add technical
--   feedback, also when the candidate is another Technical POC's (ttop_td_call). The candidate's
--   Technical POC and admins can too. Each entry is added with the person's name and time.
-- * The other POCs' calls list (interview_records_all) also gives the Tool Drive person and the
--   technical feedback.
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

alter table public.interviews add column if not exists technical_feedback text;

-- may the signed-in TTOP user work on this call? admin, the candidate's Technical POC, or its Tool Drive person
create or replace function public.ttop_may_work_call(p_id bigint) returns boolean
language sql stable security definer set search_path = public as $$
  with me as (select public.my_member_id() as mid)
  select public.is_admin() or exists (
    select 1 from interviews i
      join candidates c on c.id = i.candidate_id
      cross join me
      left join team_members t on t.id = me.mid
     where i.id = p_id and me.mid is not null
       and (c.technical_poc_id = me.mid
         or i.tool_drive_member_id = me.mid
         or (t.name is not null and lower(btrim(coalesce(i.tool_drive, ''))) in (lower(btrim(t.name)), lower(split_part(btrim(t.name), ' ', 1)))))) $$;
revoke all on function public.ttop_may_work_call(bigint) from public, anon;
grant execute on function public.ttop_may_work_call(bigint) to authenticated;

-- change the status and / or add a line of technical feedback
create or replace function public.ttop_td_call(p_id bigint, p_status text, p_line text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare i interviews%rowtype; who text; line text := nullif(btrim(coalesce(p_line, '')), '');
begin
  if not public.is_approved() then raise exception 'Not signed in'; end if;
  select * into i from interviews where id = p_id for update;
  if not found then raise exception 'Interview not found'; end if;
  if not public.ttop_may_work_call(p_id) then
    raise exception 'Only the Tool Drive person, the candidate''s Technical POC or an admin can change this call';
  end if;
  if p_status is not null and p_status not in ('Scheduled', 'Completed', 'Cancelled') then raise exception 'Unknown status %', p_status; end if;
  if p_status is not null and i.interview_status in ('Rescheduled', 'Date Pending') then
    raise exception 'This call is %: its status is changed in the Coordinator Portal', i.interview_status;
  end if;
  if line is not null and length(line) > 2500 then raise exception 'The feedback is too long'; end if;
  select coalesce(nullif(btrim(t.name), ''), p.email) into who
    from profiles p left join team_members t on t.id = public.my_member_id() where p.id = (select auth.uid());
  update interviews set
         interview_status = coalesce(p_status, interview_status),
         technical_feedback = case when line is null then technical_feedback
                                   else concat_ws(E'\n', nullif(btrim(technical_feedback), ''), line) end
   where id = p_id
  returning * into i;
  insert into activity_log (actor_email, action, entity)
  values (coalesce(public.cp_email(), who), format('TTOP: %s%s (interview #%s)',
          case when p_status is not null then 'status set to ' || p_status else '' end,
          case when line is not null then (case when p_status is not null then ', ' else '' end) || 'technical feedback added' else '' end, p_id), 'interviews');
  return jsonb_build_object('id', i.id, 'status', i.interview_status, 'technical_feedback', i.technical_feedback);
end $$;
revoke all on function public.ttop_td_call(bigint, text, text) from public, anon;
grant execute on function public.ttop_td_call(bigint, text, text) to authenticated;

-- the other POCs' calls: also the Tool Drive person and the technical feedback (new columns at the end)
create or replace view public.interview_records_all with (security_invoker = false) as
  with me as materialized (select public.is_approved() as ok, public.my_member_id() as mid)
  select i.id, c.name as candidate, i.role, cl.name as client, i.interview_date, i.interview_time,
         i.duration_minutes, i.round, tm.name as technical_poc, i.interview_type,
         i.interview_status, i.sort_key, coalesce(c.technical_poc_id = me.mid, false) as is_mine, i.prep_status,
         i.tool_drive, i.sheet_date, i.is_technical, i.marked_technical_by,
         i.tool_drive_member_id, i.technical_feedback
    from me
    cross join public.interviews i
    join public.candidates c on c.id = i.candidate_id
    join public.clients cl on cl.id = i.client_id
    left join public.team_members tm on tm.id = c.technical_poc_id
   where me.ok;
revoke all on public.interview_records_all from anon;
grant select on public.interview_records_all to authenticated;

notify pgrst, 'reload schema';
select 'Technical feedback ready' as result;
