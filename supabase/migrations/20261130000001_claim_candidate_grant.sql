-- =====================================================================
-- TTOP: "Assign to me" on Unassigned candidates (2026-11-30)
--
-- Fixes "permission denied for function claim_candidate". The setup script's final
-- "lock down functions" step took execute away from every function and did not give it
-- back to claim_candidate, so no signed-in user could take an unassigned candidate.
-- The function itself still checks that the user is an approved Technical POC.
-- Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

revoke all on function public.claim_candidate(bigint) from public, anon;
grant execute on function public.claim_candidate(bigint) to authenticated;

-- let the API see the change straight away
notify pgrst, 'reload schema';
