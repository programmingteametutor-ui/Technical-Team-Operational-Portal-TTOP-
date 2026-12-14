-- =====================================================================
-- TTOP alert cards: "✓ Done" from inside the app (2026-12-14)
--
-- When TTOP opens it shows a card for each open alert. "✓ Done" on an assessment card (documents added) is
-- saved here, the same as "✓ Done" on the phone alert, so the 12-hour assessment reminders stop.
--   ack_alert(kind, ref)   marks one alert of the signed-in person as done
--   my_alert_acks(kind)    the alerts the signed-in person marked done (last 60 days)
-- Run after 20261214000001_alerts_status.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create or replace function public.ack_alert(p_kind text, p_ref text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Sign in again'; end if;
  if p_kind not in ('n-asm') or coalesce(p_ref, '') = '' then raise exception 'Unknown alert'; end if;
  insert into push_ack (kind, ref, user_id, action, until, at) values (p_kind, p_ref, auth.uid(), 'ack', null, now())
  on conflict (kind, ref, user_id) do update set action = 'ack', until = null, at = now();
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.my_alert_acks(p_kind text) returns setof text
language sql stable security definer set search_path = public as $$
  select ref from push_ack where kind = p_kind and user_id = auth.uid() and action = 'ack' and at > now() - interval '60 days' $$;

revoke all on function public.ack_alert(text, text) from public, anon;
revoke all on function public.my_alert_acks(text) from public, anon;
grant execute on function public.ack_alert(text, text) to authenticated;
grant execute on function public.my_alert_acks(text) to authenticated;

notify pgrst, 'reload schema';
