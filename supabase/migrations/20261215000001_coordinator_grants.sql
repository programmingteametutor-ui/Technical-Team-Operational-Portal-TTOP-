-- =====================================================================
-- Coordinator Portal: "permission denied for function co_interviews" (2026-12-15)
--
-- A signed-in user must be able to call every co_* function the Coordinator page uses (each one checks
-- Coordinator access itself with co_require). This gives execute back to signed-in users wherever it is
-- missing, and never to anon. The internal helpers stay closed.
-- The first result lists the functions that were fixed (empty = nothing was missing).
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create temp table if not exists co_grant_fix (fn text);
truncate co_grant_fix;

do $g$
declare r record;
begin
  for r in
    select p.oid::regprocedure::text as sig
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'co\_%'
       and p.proname not in ('co_audit_row', 'co_client_id', 'co_recruiter_ok')     -- internal helpers: no direct calls
       and not has_function_privilege('authenticated', p.oid, 'execute')
  loop
    insert into co_grant_fix values (r.sig);
    execute format('grant execute on function %s to authenticated', r.sig);
  end loop;
  -- never open to anon
  for r in
    select p.oid::regprocedure::text as sig
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'co\_%' and has_function_privilege('anon', p.oid, 'execute')
  loop
    execute format('revoke all on function %s from public, anon', r.sig);
    if r.sig !~ '^(co_audit_row|co_client_id|co_recruiter_ok)\(' then
      execute format('grant execute on function %s to authenticated', r.sig);
    end if;
  end loop;
end $g$;

notify pgrst, 'reload schema';

select fn as "fixed (signed-in users can call it again)" from co_grant_fix order by fn;
