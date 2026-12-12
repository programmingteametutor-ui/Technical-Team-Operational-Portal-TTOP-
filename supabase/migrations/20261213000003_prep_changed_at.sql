-- =====================================================================
-- Candidate preparation alerts (2026-12-13)
--
-- The phone alerts (api/push-alerts, every 5 minutes) now also remind each Technical POC about their
-- candidates' upcoming technical calls:
--   prep Pending      -> "start preparing", again every 12 hours while it stays Pending
--   prep In Progress  -> 6 hours after it changed, "check the preparation", again every 6 hours
--   prep Done         -> no more alerts for that call
-- Tapping the alert opens TTOP with a card per candidate where the prep status can be changed.
-- This file adds interviews.prep_changed_at (set by a trigger whenever prep_status changes). Existing
-- calls start from now, so the first alerts go out from the next run.
-- Nothing else changes. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

alter table public.interviews add column if not exists prep_changed_at timestamptz;
update public.interviews set prep_changed_at = now() where prep_changed_at is null;
alter table public.interviews alter column prep_changed_at set default now();

create or replace function public.trg_interviews_prep_changed() returns trigger
language plpgsql as $$
begin
  if tg_op = 'INSERT' or new.prep_status is distinct from old.prep_status then
    new.prep_changed_at := now();
  end if;
  return new;
end $$;
drop trigger if exists t_interviews_prep_changed on public.interviews;
create trigger t_interviews_prep_changed before insert or update of prep_status on public.interviews
  for each row execute function public.trg_interviews_prep_changed();

notify pgrst, 'reload schema';
