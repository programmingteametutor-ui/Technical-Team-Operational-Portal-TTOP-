-- =====================================================================
-- TTOP Team page: who has phone alerts on (2026-12-14)
--
-- alerts_status() gives admins, per login email, how many devices have phone alerts on and when the last
-- one was turned on. Only admins; nothing else is shown (no device addresses).
-- Run after 20261213000004_notifications.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.alerts_status() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only admins'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('email', e, 'devices', n, 'last', l) order by e) from (
    select lower(coalesce(s.email, u.email)) as e, count(*) as n, max(s.created_at) as l
      from push_subscriptions s left join auth.users u on u.id = s.user_id
     group by 1) z where e is not null), '[]'::jsonb);
end $$;
revoke all on function public.alerts_status() from public, anon;
grant execute on function public.alerts_status() to authenticated;

notify pgrst, 'reload schema';
