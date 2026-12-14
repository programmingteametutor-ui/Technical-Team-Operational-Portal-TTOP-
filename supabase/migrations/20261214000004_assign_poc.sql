-- =====================================================================
-- TTOP alert card "Needs a Technical POC": pick the POC from a dropdown (2026-12-14)
--
-- assign_candidate_poc(candidate, member) sets the Technical POC of a candidate that has none yet.
-- Allowed for TTOP admins and Coordinator users. The member must be a Technical POC.
-- The change shows in the candidate's Coordinator history as "TTOP alert card".
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.assign_candidate_poc(p_cand bigint, p_poc bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c candidates%rowtype; m team_members%rowtype;
begin
  if not (public.is_admin() or public.co_role() is not null) then raise exception 'Only admins can assign a Technical POC' using errcode = '42501'; end if;
  select * into c from candidates where id = p_cand and merged_into is null for update;
  if not found then raise exception 'Candidate not found'; end if;
  select * into m from team_members where id = p_poc;
  if not found or not coalesce(m.is_technical_poc, false) then raise exception 'Choose a Technical POC'; end if;
  if c.technical_poc_id is not null and c.technical_poc_id <> p_poc then
    raise exception '% already has a Technical POC', c.name;
  end if;
  if c.technical_poc_id is distinct from p_poc then
    perform set_config('app.co_note', 'TTOP alert card', true);
    update candidates set technical_poc_id = p_poc where id = p_cand;
    perform set_config('app.co_note', '', true);
    insert into activity_log (actor_email, action, entity)
    values (public.cp_email(), format('Assigned Technical POC %s to %s (alert card)', m.name, c.name), 'candidates');
  end if;
  return jsonb_build_object('candidate', c.name, 'poc', m.name);
end $$;
revoke all on function public.assign_candidate_poc(bigint, bigint) from public, anon;
grant execute on function public.assign_candidate_poc(bigint, bigint) to authenticated;

notify pgrst, 'reload schema';
