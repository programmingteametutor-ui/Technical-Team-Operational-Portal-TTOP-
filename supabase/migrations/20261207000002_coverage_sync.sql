-- =====================================================================
-- Coverage Desk -> TTOP sync (2026-12-07): remembers which Coverage Desk call is which TTOP interview,
-- and what was last taken from Coverage Desk (so a later edit in TTOP is kept until Coverage Desk changes).
-- Only the server job writes it. Admins can read it.
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================
create table if not exists public.coverage_sync_links (
  id bigint generated always as identity primary key,
  call_id text not null unique,                                                    -- Coverage Desk calls.id
  interview_id bigint references public.interviews(id) on delete set null,
  last jsonb,                                                                      -- values last taken from Coverage Desk
  action text,                                                                     -- added / updated / same
  run_at timestamptz not null default now()
);
create index if not exists coverage_sync_links_interview on public.coverage_sync_links (interview_id);
alter table public.coverage_sync_links enable row level security;
revoke all on public.coverage_sync_links from anon;
grant select on public.coverage_sync_links to authenticated;
drop policy if exists coverage_sync_links_admin_read on public.coverage_sync_links;
create policy coverage_sync_links_admin_read on public.coverage_sync_links for select to authenticated using (public.is_admin());

notify pgrst, 'reload schema';
select 'coverage_sync_links ready' as result;
