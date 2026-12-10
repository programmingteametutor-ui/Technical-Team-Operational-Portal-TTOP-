-- Coordinator Portal: delete an interview (Interviews page: Delete on each row and in the edit window).
-- Any coordinator (or the super admin) can delete, the same people who can edit a call.
-- Unpaid incentives of the call go with it (TTOP's delete trigger t_int_deleted); paid ones stay with the
-- interview link cleared. The activity log keeps what was deleted, by whom.

create or replace function public.co_delete_interview(p_id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare x interviews%rowtype; what text; n_inc int;
begin
  perform public.co_require();
  select * into x from interviews where id = p_id for update;
  if not found then raise exception 'Interview not found'; end if;
  select count(*) into n_inc from incentives
   where interview_id = p_id and status = 'Pending' and approval_status <> 'Pending Approval';
  select format('%s · %s · %s · %s %s · %s', cd.name, cl.name, x.round, coalesce(x.interview_date::text, 'no date'),
                coalesce(to_char(x.interview_time, 'HH24:MI'), ''), x.interview_status)
    into what from candidates cd, clients cl where cd.id = x.candidate_id and cl.id = x.client_id;
  delete from interviews where id = p_id;
  insert into activity_log (actor_email, action, entity, entity_id)
  values (public.co_actor(), 'Coordinator: deleted interview ' || coalesce(what, '#' || p_id), 'interview', p_id::text);
  return jsonb_build_object('ok', true, 'id', p_id, 'incentives', n_inc);
end $$;
revoke all on function public.co_delete_interview(bigint) from public, anon;
grant execute on function public.co_delete_interview(bigint) to authenticated;

notify pgrst, 'reload schema';
select 'Coordinator: delete interview' as result;
