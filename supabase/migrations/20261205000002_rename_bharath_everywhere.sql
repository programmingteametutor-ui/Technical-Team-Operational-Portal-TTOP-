-- =====================================================================
-- "Bharath" -> "Bharat" in every other place a person's name is kept (2026-12-05)
--
-- 20261205000001 renamed the Pradeep Anna team member, the Tool Drives, the closers and the
-- incentive recipients. This one does the rest, in both portals (TTOP and Call Pilots):
--   * app_users.name, profiles.name              (login name: header, Users page, Call Pilots handler)
--   * candidates.marketing_poc
--   * interviews.prepared_by, marked_technical_by, interviewer
--   * incentives.proposed_by                     (who proposed an edit)
--   * expected_placements.created_by_name / closed_by_name
--   * team_members.tool_drive_alias, interviews.tool_drive, closers.tool_drive,
--     incentives.recipient_name / proposed_recipient (again, in case 000001 was not run)
-- Only the whole word changes ("Bharath K" -> "Bharat K"; "Bharathi" is left alone), and a value
-- with an @ (an email address, used to sign in) is never changed. A column that does not exist
-- in your database is skipped. Triggers are off while this runs, so no incentive, placement or
-- date is recalculated.
-- Run after 20261205000001. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

begin;

create temp table if not exists rename_out2 (what text, rows int);
truncate rename_out2;

alter table public.interviews disable trigger user;
alter table public.closers    disable trigger user;
alter table public.incentives disable trigger user;
alter table public.candidates disable trigger user;

do $r$
declare
  re constant text := '\mbharath\M';
  c record; n int;
begin
  for c in select * from (values
      ('team_members', 'tool_drive_alias'),
      ('app_users', 'name'), ('profiles', 'name'),
      ('candidates', 'marketing_poc'),
      ('interviews', 'tool_drive'), ('interviews', 'prepared_by'), ('interviews', 'marked_technical_by'), ('interviews', 'interviewer'),
      ('closers', 'tool_drive'),
      ('incentives', 'recipient_name'), ('incentives', 'proposed_recipient'), ('incentives', 'proposed_by'),
      ('expected_placements', 'created_by_name'), ('expected_placements', 'closed_by_name')
    ) as v(tbl, col)
  loop
    if exists (select 1 from information_schema.columns
                where table_schema = 'public' and table_name = c.tbl and column_name = c.col and data_type = 'text') then
      execute format('update public.%I set %I = regexp_replace(%I, %L, %L, %L) where %I ~* %L and position(''@'' in %I) = 0',
                     c.tbl, c.col, c.col, re, 'Bharat', 'gi', c.col, re, c.col);
      get diagnostics n = row_count;
      insert into rename_out2 values (c.tbl || '.' || c.col, n);
    else
      insert into rename_out2 values (c.tbl || '.' || c.col || ' (not in this database, skipped)', 0);
    end if;
  end loop;
end $r$;

alter table public.interviews enable trigger user;
alter table public.closers    enable trigger user;
alter table public.incentives enable trigger user;
alter table public.candidates enable trigger user;

commit;

-- Result: how many rows changed in each place
select what, rows from rename_out2;
