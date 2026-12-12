-- =====================================================================
-- TTOP Assign Calls: each team member's WhatsApp name (2026-12-13)
--
-- The Assign Calls page writes a WhatsApp message with "@<name>" for the Tool Drive and supports of
-- each call. A person's WhatsApp name is often not their portal name ("Gopal Etutor"), so it is kept
-- here; admins set it on Assign Calls > WhatsApp names. Empty = the portal name is used.
-- Nothing else changes. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

alter table public.team_members add column if not exists whatsapp_name text;

notify pgrst, 'reload schema';
