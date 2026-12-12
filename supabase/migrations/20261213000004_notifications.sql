-- =====================================================================
-- More phone alerts: Technical POCs, the technical coordinator and the Call Pilots coordinator (2026-12-13)
--
-- The 5-minute phone alerts (api/push-alerts) also send:
--   Technical POC     a new candidate assigned to them · a new interview for their candidate (connect for prep)
--                     · an assessment call: add the documents (every 12 h until "✓ Done" on the alert)
--   coordinator       candidates with a Round 2+ call (or a technical 1st round of 60+ minutes) and no
--                     Technical POC (every 12 h) · interviews added today, technical and 1st round, at 10:00 AM
--                     and 2:00 PM IST · new assessment calls · a new call with the same client and round as
--                     another candidate's call
--   callpilots        new candidates with no Recruiter POC (every 12 h) · today's calls that still need a Tool
--                     Drive (10:00 AM, 2:00 PM, 6:00 PM IST) · calls marked "Support needed"
-- Who is the coordinator / callpilots person: the rows of alert_roles (add them with the SQL in the chat,
-- not in this file). They get the alerts on every device where they turned phone alerts on (TTOP, or
-- Call Pilots: "🔔 Phone alerts" at the bottom of the menu).
--
-- This file: candidates.poc_assigned_at (when the Technical POC was set), push_subscriptions.email,
-- alert_roles, and cp_push_subscribe / cp_push_unsubscribe for Call Pilots users.
-- Run after 20261213000003_prep_changed_at.sql. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

-- 1. When a candidate got their Technical POC (existing candidates stay empty: no alert for them)
alter table public.candidates add column if not exists poc_assigned_at timestamptz;
create or replace function public.trg_candidates_poc_assigned() returns trigger
language plpgsql as $$
begin
  if new.technical_poc_id is not null and (tg_op = 'INSERT' or new.technical_poc_id is distinct from old.technical_poc_id) then
    new.poc_assigned_at := now();
  end if;
  return new;
end $$;
drop trigger if exists t_candidates_poc_assigned on public.candidates;
create trigger t_candidates_poc_assigned before insert or update of technical_poc_id on public.candidates
  for each row execute function public.trg_candidates_poc_assigned();

-- 2. The login email of each device with alerts on (alerts for a role go to that email's devices)
alter table public.push_subscriptions add column if not exists email text;
update public.push_subscriptions s set email = lower(u.email) from auth.users u where u.id = s.user_id and s.email is null;
create or replace function public.trg_push_sub_email() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.email := lower(coalesce((select u.email from auth.users u where u.id = new.user_id), new.email));
  return new;
end $$;
revoke all on function public.trg_push_sub_email() from public, anon, authenticated;
drop trigger if exists t_push_sub_email on public.push_subscriptions;
create trigger t_push_sub_email before insert or update of user_id on public.push_subscriptions
  for each row execute function public.trg_push_sub_email();
create index if not exists push_subscriptions_email on public.push_subscriptions (email);

-- 3. Who gets the coordinator alerts (only the server reads it)
create table if not exists public.alert_roles (
  role text not null check (role in ('coordinator', 'callpilots')),
  email text not null,
  primary key (role, email)
);
alter table public.alert_roles enable row level security;
revoke all on public.alert_roles from anon, authenticated;

-- 4. Call Pilots users turn alerts on through these (TTOP users keep writing push_subscriptions directly)
create or replace function public.cp_push_subscribe(p_endpoint text, p_p256dh text, p_auth text, p_ua text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'Sign in again'; end if;
  if public.cp_role() is null then raise exception 'No Call Pilots access'; end if;
  if coalesce(p_endpoint, '') = '' or coalesce(p_p256dh, '') = '' or coalesce(p_auth, '') = '' then raise exception 'This browser did not give a push address'; end if;
  delete from push_subscriptions where endpoint = p_endpoint;
  insert into push_subscriptions (user_id, endpoint, p256dh, auth, user_agent) values (uid, p_endpoint, p_p256dh, p_auth, left(p_ua, 200));
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.cp_push_unsubscribe(p_endpoint text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  delete from push_subscriptions where endpoint = p_endpoint and user_id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.cp_push_subscribe(text, text, text, text) from public, anon;
revoke all on function public.cp_push_unsubscribe(text) from public, anon;
grant execute on function public.cp_push_subscribe(text, text, text, text) to authenticated;
grant execute on function public.cp_push_unsubscribe(text) to authenticated;

notify pgrst, 'reload schema';
