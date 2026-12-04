-- =====================================================================
-- Rename "Bharath" to "Bharat" (2026-12-05)
--
-- Everywhere the name is stored as text:
--   * team_members.name / tool_drive_alias   (the person himself, both portals)
--   * interviews.tool_drive                  (Tool Drive of every call)
--   * closers.tool_drive                     (month-end closer lists)
--   * incentives.recipient_name / proposed_recipient
-- Only the whole word changes ("Bharath K" -> "Bharat K"; "Bharathi" is left alone).
-- The interview / closer / incentive triggers are switched off while this runs, so the
-- rename never recalculates an incentive, a placement or a date. Ids do not change.
-- If a separate member named "Bharat" already exists, the "Bharath" calls and incentives are
-- moved onto that member and the old "Bharath" row is left for you to remove on the Team page.
-- Safe to run again (the second run finds nothing to change).
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

begin;

create temp table if not exists rename_out (what text, rows int);
truncate rename_out;

alter table public.interviews disable trigger user;
alter table public.closers    disable trigger user;
alter table public.incentives disable trigger user;

do $r$
declare
  re   constant text := '\mbharath\M';
  n    int;
  old_ids bigint[];
  new_id  bigint;
begin
  select array_agg(id) into old_ids from team_members where name ~* re;
  select min(id) into new_id from team_members where name ~* '\mbharat\M' and not (name ~* re);

  if new_id is not null and old_ids is not null then
    -- both exist: point everything at the "Bharat" member
    update interviews set tool_drive_member_id = new_id where tool_drive_member_id = any(old_ids);
    get diagnostics n = row_count; insert into rename_out values ('interviews moved to the existing Bharat member', n);
    update incentives set recipient_member_id = new_id where recipient_member_id = any(old_ids);
    get diagnostics n = row_count; insert into rename_out values ('incentives moved to the existing Bharat member', n);
    update team_members set tool_drive_alias = null where id = any(old_ids) and tool_drive_alias ~* re;
    insert into rename_out values ('old "Bharath" member left in place (remove it on the Team page): ids ' || array_to_string(old_ids, ', '), 0);
  else
    update team_members set name = regexp_replace(name, re, 'Bharat', 'gi') where name ~* re;
    get diagnostics n = row_count; insert into rename_out values ('team members renamed', n);
  end if;

  update team_members set tool_drive_alias = regexp_replace(tool_drive_alias, re, 'Bharat', 'gi') where tool_drive_alias ~* re;
  get diagnostics n = row_count; insert into rename_out values ('Tool Drive aliases', n);

  update interviews set tool_drive = regexp_replace(tool_drive, re, 'Bharat', 'gi') where tool_drive ~* re;
  get diagnostics n = row_count; insert into rename_out values ('interviews (Tool Drive)', n);

  update closers set tool_drive = regexp_replace(tool_drive, re, 'Bharat', 'gi') where tool_drive ~* re;
  get diagnostics n = row_count; insert into rename_out values ('closers (Tool Drive)', n);

  update incentives set recipient_name = regexp_replace(recipient_name, re, 'Bharat', 'gi') where recipient_name ~* re;
  get diagnostics n = row_count; insert into rename_out values ('incentives (recipient)', n);

  update incentives set proposed_recipient = regexp_replace(proposed_recipient, re, 'Bharat', 'gi') where proposed_recipient ~* re;
  get diagnostics n = row_count; insert into rename_out values ('incentives (proposed recipient)', n);
end $r$;

alter table public.interviews enable trigger user;
alter table public.closers    enable trigger user;
alter table public.incentives enable trigger user;

commit;

-- Result: how many rows changed in each place
select what, rows from rename_out;
