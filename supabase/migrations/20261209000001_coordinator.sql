-- =====================================================================
-- Coordinator Portal (2026-12-09)
--
-- A separate Coordinator view (/coordinator/) on the same data as TTOP and Call Pilots:
-- Candidates · Interviews · Closures · Incentives, and the alerts shown at every login.
-- Who may open it: People page > tick "Coordinator" (app_users.portals contains 'coordinator');
-- super admins always may. Every read and write goes through the co_* functions below.
--
-- New in the data (nothing existing is removed):
--   candidates.merged_into / archived_at      a merged duplicate is archived, never deleted (unmerge for 7 days)
--   interviews.backfilled                      a past round entered only to complete the history: earns nothing
--   interviews.call_type / call_team / co_flags  Interview or Phone Interview, the team heading, flags such as
--                                              "first_interview", "record_not_listed"
--   closers.closure_date / round_placed / tool_drive_member_id / salary_* / parent_company / poc_here
--   co_pending        Tool Drive list lines without interview details (Date Pending queue)
--   incentive_months  month close (lock) and reopen
--   audit_log         every change to candidates, interviews, closers and incentives: who, when, old, new
--   co_merges, co_not_dupes
--
-- Incentive rules (the amounts and the interview-date rule stay as they are):
--   * A Backfilled round earns nothing, and its person is not paid when the next round is added.
--   * The placing round's person gets only the 2,000: no round progression incentive from that round.
--   * Technical POC 2,000 once per candidate, ever: the first closure (earliest closure date; the
--     coordinator may choose another one). Was: once per month.
--   * A closed month is locked: an incentive in it cannot be added, moved or removed until it is reopened.
--
-- PREVIEW FIRST for existing data (step 7): as it is, step 7 changes nothing - it lists what WOULD
-- change for candidates placed with more than one client (Technical POC once) and for placements
-- followed by a later round. Look at the result, then change false to true on the line that starts
-- with  apply_changes  and run again. Steps 1-6 are saved in both runs.
-- Run after 20261208000003. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

set statement_timeout = 0;

-- ---------- 1. Who may open the Coordinator portal ----------
alter table public.app_users drop constraint if exists app_users_portals_check;
alter table public.app_users add constraint app_users_portals_check
  check (portals <@ array['ttop','callpilots','coordinator']::text[]);

create or replace function public.co_role() returns text
language sql stable security definer set search_path = public as $$
  select a.role from app_users a
   where a.email = public.cp_email() and a.email <> '' and a.active
     and (a.role = 'super_admin' or 'coordinator' = any(a.portals)) $$;

create or replace function public.co_require() returns text
language plpgsql stable security definer set search_path = public as $$
declare r text := public.co_role();
begin
  if r is null then raise exception 'Not allowed: no Coordinator access' using errcode = '42501'; end if;
  return r;
end $$;

-- the list day in India: until 06:00 IST it is still the previous day's list
create or replace function public.co_today() returns date
language sql stable as $$ select ((now() at time zone 'Asia/Kolkata') - interval '6 hours')::date $$;

create or replace function public.co_actor() returns text
language sql stable as $$
  select coalesce(nullif(public.cp_email(), ''), nullif(current_setting('app.co_actor', true), ''), 'system') $$;

-- ---------- 2. New columns and tables ----------
alter table public.candidates add column if not exists merged_into bigint references public.candidates(id) on delete set null;
alter table public.candidates add column if not exists archived_at timestamptz;
create index if not exists candidates_merged on public.candidates (merged_into) where merged_into is not null;
-- a merged (archived) candidate is not listed in TTOP either
drop policy if exists cand_not_merged on public.candidates;
create policy cand_not_merged on public.candidates as restrictive for select to authenticated using (merged_into is null);

alter table public.interviews add column if not exists backfilled boolean not null default false;
alter table public.interviews add column if not exists call_type text;
alter table public.interviews add column if not exists call_team text;
alter table public.interviews add column if not exists co_flags text[] not null default '{}';

alter table public.closers add column if not exists closure_date date;
alter table public.closers add column if not exists round_placed text;
alter table public.closers add column if not exists tool_drive_member_id bigint references public.team_members(id) on delete set null;
alter table public.closers add column if not exists salary_amount numeric(14,2);
alter table public.closers add column if not exists salary_currency text;
alter table public.closers add column if not exists salary_unit text;
alter table public.closers add column if not exists salary_ok boolean;
alter table public.closers add column if not exists parent_company text;
alter table public.closers add column if not exists poc_here boolean not null default false;

create table if not exists public.co_pending (
  id            bigint generated always as identity primary key,
  list_date     date not null,
  candidate_name text not null,
  country       text,
  call_time     time,
  team          text,
  td_name       text,
  td_member_id  bigint references public.team_members(id) on delete set null,
  flags         text[] not null default '{}',
  raw           text,
  candidate_id  bigint references public.candidates(id) on delete set null,
  reason        text,                                  -- details missing / record not listed / ...
  status        text not null default 'open' check (status in ('open','completed','dismissed')),
  interview_id  bigint references public.interviews(id) on delete set null,
  created_by    text,
  created_at    timestamptz not null default now(),
  closed_at     timestamptz,
  closed_by     text,
  note          text
);
create index if not exists co_pending_open on public.co_pending (list_date) where status = 'open';

create table if not exists public.co_not_dupes (
  a bigint not null, b bigint not null, by text, at timestamptz not null default now(),
  primary key (a, b), check (a < b)
);

create table if not exists public.co_merges (
  id          bigint generated always as identity primary key,
  from_id     bigint not null,
  into_id     bigint not null,
  moved       jsonb not null default '{}',     -- {table: {col, ids[]}}
  cancelled   jsonb not null default '[]',     -- [{id, status, notes}] duplicate calls set to Cancelled
  repointed   jsonb not null default '[]',     -- [[incentive id, old interview id]]
  removed     jsonb not null default '[]',     -- incentive rows removed as the same incentive twice
  into_before jsonb,
  from_before jsonb,
  by          text,
  at          timestamptz not null default now(),
  undone_at   timestamptz,
  undone_by   text
);

create table if not exists public.incentive_months (
  month  date primary key check (month = date_trunc('month', month)::date),
  locked boolean not null default false,
  reason text,
  by     text,
  at     timestamptz not null default now()
);

create table if not exists public.audit_log (
  id           bigint generated always as identity primary key,
  at           timestamptz not null default now(),
  actor        text,
  entity       text not null,
  entity_id    bigint,
  candidate_id bigint,
  action       text not null,
  changes      jsonb,
  note         text
);
create index if not exists audit_log_candidate on public.audit_log (candidate_id, at desc);
create index if not exists audit_log_entity on public.audit_log (entity, entity_id, at desc);

do $g$
declare t text;
begin
  foreach t in array array['co_pending','co_not_dupes','co_merges','incentive_months','audit_log'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $g$;

-- existing closers: the round placed and the Tool Drive person from the last live round with that client
update public.closers k set
  round_placed = coalesce(k.round_placed, s.round),
  tool_drive_member_id = coalesce(k.tool_drive_member_id, public.cp_match_member(k.tool_drive), s.tool_drive_member_id),
  closure_date = coalesce(k.closure_date, (k.closer_month + interval '1 month' - interval '1 day')::date)
  from (select distinct on (x.candidate_id, x.client_id) x.candidate_id, x.client_id, x.round, x.tool_drive_member_id
          from public.interviews x
         where x.interview_status not in ('Cancelled','Date Pending','Rescheduled') and x.round <> 'Loop'
         order by x.candidate_id, x.client_id, (x.placement_status = 'Placed') desc nulls last, x.round_rank desc, x.sort_key desc) s
 where s.candidate_id = k.candidate_id and s.client_id = k.client_id
   and (k.round_placed is null or k.tool_drive_member_id is null or k.closure_date is null);
update public.closers k set closure_date = (k.closer_month + interval '1 month' - interval '1 day')::date where k.closure_date is null;

-- ---------- 3. Audit log: who changed what, when, old and new value ----------
create or replace function public.co_audit_row() returns trigger
language plpgsql security definer set search_path = public as $$
declare o jsonb; n jsonb; ch jsonb := '{}'::jsonb; k text; eid bigint; cid bigint;
  skip text[] := array['updated_at','sort_key','round_rank','created_at','marked_technical_at'];
begin
  if tg_op <> 'INSERT' then o := to_jsonb(old); end if;
  if tg_op <> 'DELETE' then n := to_jsonb(new); end if;
  if tg_op = 'UPDATE' then
    for k in select jsonb_object_keys(n) loop
      if not (k = any(skip)) and (o -> k) is distinct from (n -> k) then
        ch := ch || jsonb_build_object(k, jsonb_build_array(o -> k, n -> k));
      end if;
    end loop;
    if ch = '{}'::jsonb then return null; end if;
  elsif tg_op = 'INSERT' then ch := jsonb_strip_nulls(n) - skip;
  else ch := jsonb_strip_nulls(o) - skip;
  end if;
  eid := coalesce(n ->> 'id', o ->> 'id')::bigint;
  cid := case when tg_table_name = 'candidates' then eid else coalesce(n ->> 'candidate_id', o ->> 'candidate_id')::bigint end;
  insert into audit_log (actor, entity, entity_id, candidate_id, action, changes, note)
  values (public.co_actor(), tg_table_name, eid, cid, lower(tg_op), ch, nullif(current_setting('app.co_note', true), ''));
  return null;
end $$;
revoke all on function public.co_audit_row() from public, anon, authenticated;

do $g$
declare t text;
begin
  foreach t in array array['candidates','interviews','closers','incentives'] loop
    execute format('drop trigger if exists t_co_audit on public.%I', t);
    execute format('create trigger t_co_audit after insert or update or delete on public.%I for each row execute function public.co_audit_row()', t);
  end loop;
end $g$;

-- ---------- 4. Month close: incentives of a closed month are locked ----------
create or replace function public.co_month_locked(d date) returns boolean
language sql stable security definer set search_path = public as $$
  select d is not null and exists (select 1 from incentive_months m where m.month = date_trunc('month', d)::date and m.locked) $$;

create or replace function public.trg_incentive_lock() returns trigger
language plpgsql security definer set search_path = public as $$
declare d date;
begin
  if tg_op = 'INSERT' then
    -- an insert that only meets the existing row (ON CONFLICT) is decided by the update below
    if public.co_month_locked(new.event_date) and not exists (
         select 1 from incentives x where x.candidate_id = new.candidate_id and x.client_id = new.client_id
            and x.round_label = new.round_label and x.incentive_type = new.incentive_type) then
      d := new.event_date;
    end if;
  elsif tg_op = 'UPDATE' then
    -- paying, approving or linking the person is fine; the person, amount, date or the incentive itself is locked
    if (public.co_month_locked(old.event_date) or public.co_month_locked(new.event_date))
       and (old.recipient_name is distinct from new.recipient_name or old.amount is distinct from new.amount
            or old.event_date is distinct from new.event_date or old.round_label is distinct from new.round_label
            or old.incentive_type is distinct from new.incentive_type or old.client_id is distinct from new.client_id) then
      d := case when public.co_month_locked(old.event_date) then old.event_date else new.event_date end;
    end if;
  elsif public.co_month_locked(old.event_date) then
    d := old.event_date;
  end if;
  if d is not null then
    raise exception 'Incentives of % are closed. Reopen the month first (Coordinator > Incentives).', to_char(d, 'Mon YYYY')
      using errcode = 'P0001';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
revoke all on function public.trg_incentive_lock() from public, anon, authenticated;
drop trigger if exists t_inc_zlock on public.incentives;
create trigger t_inc_zlock before insert or update or delete on public.incentives
  for each row execute function public.trg_incentive_lock();

-- ---------- 5. Incentive rules ----------
-- 5a. Round progression (same as 20261208000002) + Backfilled rounds earn nothing + no progression
--     incentive from the round the candidate was placed at (that person gets the 2,000 only)
create or replace function public.generate_incentives(p_interview bigint) returns void
language plpgsql security definer set search_path = public as $$
declare i interviews%rowtype; p interviews%rowtype; ptd text; lbl text; ok boolean; dated boolean;
begin
  select * into i from interviews where id = p_interview;
  if not found or i.interview_status in ('Cancelled','Date Pending') or i.round = 'Loop'
     or i.interview_date is null then return; end if;

  select * into p from interviews x
   where x.candidate_id = i.candidate_id and x.client_id = i.client_id and x.id <> i.id
     and x.interview_status not in ('Cancelled','Date Pending') and x.interview_date is not null
     and x.round <> 'Loop' and x.round_rank < i.round_rank
   order by x.round_rank desc, x.sort_key desc limit 1;

  if found then
    -- the previous round's Tool Drive: the person the interview is linked to, else the name matched to a member
    ptd := coalesce((select tm.name from team_members tm where tm.id = p.tool_drive_member_id), public.tm_canon(p.tool_drive));
    ok := ptd = '' or p.tool_drive_member_id is not null or public.is_team_name(ptd);
    -- NEW: a Backfilled round (history only) earns nothing, and pays nothing when the next round comes
    ok := ok and not coalesce(i.backfilled, false) and not coalesce(p.backfilled, false);
    -- NEW: the placing round's person receives only the placement incentive
    ok := ok and p.placement_status is distinct from 'Placed'
             and not exists (select 1 from closers k where k.candidate_id = i.candidate_id and k.client_id = i.client_id
                                                    and k.round_placed = p.round);
    lbl := p.round || ' → ' || i.round;
    -- the date (and link) come from the first live call of this round: never a Rescheduled one
    -- (it keeps its old date), and with two calls of the same round the earlier one, so they do not flip
    dated := i.interview_status <> 'Rescheduled' and not exists (
      select 1 from interviews y where y.candidate_id = i.candidate_id and y.client_id = i.client_id and y.id <> i.id
         and y.round = i.round and y.interview_status not in ('Cancelled','Date Pending','Rescheduled')
         and y.interview_date is not null and (y.sort_key, y.id) < (i.sort_key, i.id));
    if ok then
      insert into incentives (candidate_id, client_id, interview_id, round_label, incentive_type, recipient_name, amount, event_date)
      values (i.candidate_id, i.client_id, i.id, lbl, 'Round progression (previous Tool Drive)', ptd,
              case when i.round_rank = 2 then 100 else 500 end, i.interview_date)
      on conflict (candidate_id, client_id, round_label, incentive_type)
      do update set recipient_name = excluded.recipient_name,
                    event_date   = case when dated then excluded.event_date   else incentives.event_date end,
                    interview_id = case when dated then excluded.interview_id else incentives.interview_id end
         where incentives.status = 'Pending' and incentives.approval_status <> 'Pending Approval'
           and incentives.reviewed_by is null
           and (incentives.recipient_name is distinct from excluded.recipient_name
             or (dated and (incentives.event_date is distinct from excluded.event_date
                         or incentives.interview_id is distinct from excluded.interview_id)));
    else
      delete from incentives
       where candidate_id = i.candidate_id and client_id = i.client_id and round_label = lbl
         and incentive_type = 'Round progression (previous Tool Drive)'
         and status = 'Pending' and approval_status <> 'Pending Approval' and reviewed_by is null;
    end if;
  end if;

  -- any round marked Placed
  if i.placement_status = 'Placed' then
    perform public._placement_incentives(i.candidate_id, i.client_id,
      coalesce((select tm.name from team_members tm where tm.id = i.tool_drive_member_id), i.tool_drive), i.interview_date, i.id, false);
    if not exists (select 1 from closers k where k.candidate_id = i.candidate_id and k.client_id = i.client_id) then
      update incentives set closer_check = 'Waiting for closer list'
       where candidate_id = i.candidate_id and client_id = i.client_id
         and incentive_type like 'Final + Placed%' and status = 'Pending' and closer_check is null;
    end if;
  end if;
end $$;

-- 5b. Placement (same as 20261205000005) + the closure's Tool Drive person + Technical POC once per candidate
create or replace function public._placement_incentives(
  p_cand bigint, p_client bigint, p_td text, p_date date, p_int bigint, p_move_date boolean)
returns void language plpgsql security definer set search_path = public as $$
declare ktd text; poc_name text; poc_id bigint; td text := btrim(coalesce(p_td, '')); td_id bigint; td_team boolean; same boolean;
  earlier boolean; first_client bigint;
begin
  if exists (select 1 from incentives where candidate_id = p_cand and client_id = p_client
             and round_label = 'Final' and incentive_type like 'Final + Placed%' and status = 'Paid') then
    return;
  end if;
  -- no Tool Drive given -> the interview's (the Placed / Final one first)
  if td = '' then
    select coalesce((select tm.name from team_members tm where tm.id = x.tool_drive_member_id), btrim(x.tool_drive)) into td
      from interviews x
     where x.candidate_id = p_cand and x.client_id = p_client and coalesce(btrim(x.tool_drive), '') <> ''
       and coalesce(x.interview_status, '') not in ('Cancelled', 'Rescheduled') and coalesce(x.round, '') <> 'Loop'
     order by (x.placement_status = 'Placed') desc nulls last, (x.round = 'Final') desc nulls last, x.interview_date desc nulls last, x.id desc
     limit 1;
    td := coalesce(td, '');
  end if;
  -- the month-end closure decides the Tool Drive when it names one (NEW: its linked person first)
  select nullif(btrim(coalesce((select tm.name from team_members tm where tm.id = k.tool_drive_member_id), k.tool_drive, '')), '')
    into ktd from closers k
   where k.candidate_id = p_cand and k.client_id = p_client order by k.closer_month desc limit 1;
  if ktd is not null then td := ktd; end if;
  td_id := case when td = '' then null else public.cp_match_member(td) end;
  td := public.tm_canon(td);
  select c.technical_poc_id, tm.name into poc_id, poc_name from candidates c
    left join team_members tm on tm.id = c.technical_poc_id where c.id = p_cand;
  td_team := td <> '' and public.is_team_name(td);
  same := td_team and poc_id is not null and td_id = poc_id;

  -- NEW: the Technical POC is paid once per candidate, ever: for the first closure (earliest closure
  -- date), unless the coordinator chose another closure (closers.poc_here), or it was already paid
  select z.client_id into first_client from (
      select k.client_id, k.poc_here as pick, coalesce(k.closure_date, (k.closer_month + interval '1 month' - interval '1 day')::date) as d
        from closers k where k.candidate_id = p_cand
      union all
      select x.client_id, false, min(x.interview_date)
        from interviews x
       where x.candidate_id = p_cand and x.placement_status = 'Placed' and x.interview_date is not null
         and not exists (select 1 from closers k2 where k2.candidate_id = p_cand and k2.client_id = x.client_id)
       group by x.client_id) z
   order by z.pick desc, z.d asc nulls last, z.client_id
   limit 1;
  earlier := (first_client is not null and first_client <> p_client)
          or exists (select 1 from incentives y where y.candidate_id = p_cand and y.client_id <> p_client and y.status = 'Paid'
                        and y.incentive_type in ('Final + Placed (Candidate POC)', 'Final + Placed (Tool Drive & Candidate POC)'));
  if earlier then
    delete from incentives
     where candidate_id = p_cand and client_id = p_client and round_label = 'Final'
       and status = 'Pending' and approval_status <> 'Pending Approval' and reviewed_by is null
       and incentive_type in ('Final + Placed (Candidate POC)', 'Final + Placed (Tool Drive & Candidate POC)');
    poc_name := null;
    same := false;
  end if;

  -- remove unpaid rows that no longer fit
  delete from incentives
   where candidate_id = p_cand and client_id = p_client and round_label = 'Final'
     and status = 'Pending' and approval_status <> 'Pending Approval' and reviewed_by is null
     and ( (same and incentive_type in ('Final + Placed (Tool Drive)', 'Final + Placed (Candidate POC)'))
        or (not same and incentive_type = 'Final + Placed (Tool Drive & Candidate POC)')
        or (td <> '' and not td_team and incentive_type = 'Final + Placed (Tool Drive)' and recipient_name = '') );

  if same then
    insert into incentives (candidate_id, client_id, interview_id, round_label, incentive_type, recipient_name, amount, event_date)
    values (p_cand, p_client, p_int, 'Final', 'Final + Placed (Tool Drive & Candidate POC)', td, 4000, p_date)
    on conflict (candidate_id, client_id, round_label, incentive_type)
    do update set
      recipient_name = case when incentives.status = 'Pending' and incentives.approval_status <> 'Pending Approval'
                                 and incentives.reviewed_by is null and excluded.recipient_name <> ''
                            then excluded.recipient_name else incentives.recipient_name end,
      event_date = case when p_move_date and incentives.status = 'Pending' then excluded.event_date else incentives.event_date end;
  else
    if td = '' or td_team then
      insert into incentives (candidate_id, client_id, interview_id, round_label, incentive_type, recipient_name, amount, event_date)
      values (p_cand, p_client, p_int, 'Final', 'Final + Placed (Tool Drive)', td, 2000, p_date)
      on conflict (candidate_id, client_id, round_label, incentive_type)
      do update set
        recipient_name = case when incentives.recipient_name = '' or (excluded.recipient_name <> ''
                                   and incentives.status = 'Pending' and incentives.approval_status <> 'Pending Approval'
                                   and incentives.reviewed_by is null)
                              then excluded.recipient_name else incentives.recipient_name end,
        event_date = case when p_move_date and incentives.status = 'Pending' then excluded.event_date else incentives.event_date end;
    end if;
    if poc_name is not null then
      insert into incentives (candidate_id, client_id, interview_id, round_label, incentive_type, recipient_name, amount, event_date)
      values (p_cand, p_client, p_int, 'Final', 'Final + Placed (Candidate POC)', poc_name, 2000, p_date)
      on conflict (candidate_id, client_id, round_label, incentive_type)
      do update set event_date = case when p_move_date and incentives.status = 'Pending' then excluded.event_date else incentives.event_date end;
    end if;
  end if;
end $$;
revoke all on function public._placement_incentives(bigint, bigint, text, date, bigint, boolean) from public, anon, authenticated;

-- 5c. Recalculation on interview changes: unchanged, except that a candidate merge (app.co_freeze)
--     moves interviews without recalculating anything (incentives already earned never change)
create or replace function public.trg_interview_incentives() returns trigger
language plpgsql security definer set search_path = public as $$
declare r bigint;
begin
  if current_setting('app.co_freeze', true) = 'on' then return new; end if;
  delete from incentives x
   where x.interview_id = new.id and x.status = 'Pending' and x.approval_status <> 'Pending Approval'
     and ( new.interview_status in ('Cancelled','Date Pending') or new.round = 'Loop' or new.interview_date is null
        or (x.incentive_type like 'Final + Placed%' and new.placement_status is distinct from 'Placed'
            and not exists (select 1 from closers k where k.candidate_id = new.candidate_id and k.client_id = new.client_id))
        or (x.incentive_type like 'Round progression%' and x.round_label not like ('% → ' || new.round)) );
  perform generate_incentives(new.id);
  for r in select id from interviews
           where candidate_id = new.candidate_id and client_id = new.client_id and id <> new.id loop
    perform generate_incentives(r);
  end loop;
  return new;
end $$;
drop trigger if exists t_int_incentives on public.interviews;
create trigger t_int_incentives
  after insert or update of candidate_id, client_id, round, interview_date, interview_time,
                            interview_status, placement_status, tool_drive, tool_drive_member_id, backfilled
  on public.interviews for each row execute function public.trg_interview_incentives();

create or replace function public.trg_cand_poc_changed() returns trigger
language plpgsql security definer set search_path = public as $$
declare n text; r record;
begin
  if current_setting('app.co_freeze', true) = 'on' then return new; end if;
  select name into n from team_members where id = new.technical_poc_id;
  update incentives set recipient_name = coalesce(n, '')
   where candidate_id = new.id and incentive_type = 'Final + Placed (Candidate POC)'
     and status = 'Pending' and approval_status <> 'Pending Approval';
  for r in select id from interviews where candidate_id = new.id and placement_status = 'Placed' loop
    perform generate_incentives(r.id);
  end loop;
  return new;
end $$;

-- ---------- 6. Coordinator functions ----------
-- name keys: "Nagoor basha Shaik" = "Nagoor Basha Shaik", "Ravi Kumar" = "Ravikumar"
create or replace function public.co_sq(t text) returns text language sql immutable parallel safe as $$
  select regexp_replace(
           regexp_replace(translate(lower(coalesce(t, '')), 'áàâäãåéèêëíìîïóòôöõúùûüñç', 'aaaaaaeeeeiiiiooooouuuunc'),
                          '\m(mr|mrs|ms|dr)\M\.?', '', 'g'),
           '[^a-z0-9]+', '', 'g') $$;

-- country of a location: "UK", "London, United Kingdom" -> uk
create or replace function public.co_loc(t text) returns text language sql immutable parallel safe as $$
  select case
    when l = '' then ''
    when l ~ '\m(uk|u\.k\.?|united kingdom|england|scotland|wales|britain|gb|london)\M' then 'uk'
    when l ~ '\m(usa|us|u\.s\.a?\.?|united states|america)\M' then 'us'
    when l ~ '\m(ireland|irl|ir|ie|dublin)\M' then 'ie'
    when l ~ '\m(canada|ca)\M' then 'ca'
    when l ~ '\m(australia|aus|au)\M' then 'au'
    when l ~ '\m(uae|united arab emirates|dubai)\M' then 'ae'
    when l ~ '\m(india|in)\M' then 'in'
    else regexp_replace(l, '[^a-z]+', '', 'g') end
  from (select lower(btrim(coalesce(t, ''))) as l) z $$;

create or replace function public.co_me() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r text := public.co_require();
begin
  return jsonb_build_object('email', public.cp_email(), 'role', r, 'isSuper', r = 'super_admin', 'today', public.co_today(),
    'name', coalesce((select a.name from app_users a where a.email = public.cp_email()),
                     (select tm.name from team_members tm where lower(btrim(tm.email)) = public.cp_email() limit 1), public.cp_email()));
end $$;

create or replace function public.co_lookups() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return jsonb_build_object(
    'today', public.co_today(),
    'members', coalesce((select jsonb_agg(jsonb_build_object('id', tm.id, 'name', tm.name, 'team', tm.call_pilot_team,
                 'poc', tm.is_technical_poc, 'td', tm.is_tool_drive or coalesce(tm.is_call_pilot, false), 'alias', tm.tool_drive_alias) order by tm.name)
                 from team_members tm), '[]'::jsonb),
    'clients', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'aliases', c.aliases) order by c.name) from clients c), '[]'::jsonb),
    'recruiters', coalesce((select jsonb_agg(x order by x) from (select distinct btrim(marketing_poc) x from candidates
                 where coalesce(btrim(marketing_poc), '') <> '' and merged_into is null) z), '[]'::jsonb),
    'locked', coalesce((select jsonb_agg(to_char(m.month, 'YYYY-MM') order by m.month) from incentive_months m where m.locked), '[]'::jsonb));
end $$;

-- client by name (exact, alias, or the same name without Inc / Ltd ...); created when new
create or replace function public.co_client_id(p_name text, p_create boolean default true) returns bigint
language plpgsql security definer set search_path = public as $$
declare v text := btrim(coalesce(p_name, '')); k text := public.client_key(p_name); r bigint;
begin
  if v = '' then return null; end if;
  select id into r from clients
   where lower(name) = lower(v) or exists (select 1 from unnest(aliases) a where lower(btrim(a)) = lower(v))
      or (k <> '' and public.client_key(name) = k)
   order by (lower(name) = lower(v)) desc, id limit 1;
  if r is null and p_create then
    begin
      insert into clients (name) values (v) returning id into r;
    exception when unique_violation then
      select id into r from clients where lower(name) = lower(v) limit 1;
    end;
  end if;
  return r;
end $$;
revoke all on function public.co_client_id(text, boolean) from public, anon, authenticated;

-- probable duplicate candidate records (not interviews): same name + same country, same phone or email,
-- or a very similar name in the same country. Pairs marked "not the same" are left out.
create or replace function public._co_dup_pairs() returns table (a bigint, b bigint, reasons text[], strong boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  perform set_config('pg_trgm.similarity_threshold', '0.8', true);
  return query
  with c as (select x.id, x.name, public.co_sq(x.name) as sq, public.name_key(x.name) as nk, public.co_loc(x.location) as lk,
                    public.phone_key(x.phone) as pk, nullif(lower(btrim(x.email)), '') as em
               from candidates x where x.merged_into is null),
  p as (
    select c1.id as a, c2.id as b, 'Same name'::text as r, false as s from c c1 join c c2 on c1.sq = c2.sq and c1.id < c2.id
     where c1.sq <> '' and (c1.lk = c2.lk or c1.lk = '' or c2.lk = '')
    union all
    select c1.id, c2.id, 'Same name, words in another order', false from c c1 join c c2 on c1.nk = c2.nk and c1.id < c2.id
     where c1.nk <> '' and c1.sq <> c2.sq and (c1.lk = c2.lk or c1.lk = '' or c2.lk = '')
    union all
    select c1.id, c2.id, 'Same phone', true from c c1 join c c2 on c1.pk = c2.pk and c1.id < c2.id
    union all
    select c1.id, c2.id, 'Same email', true from c c1 join c c2 on c1.em = c2.em and c1.id < c2.id
    union all
    select x1.id, x2.id, 'Similar name', false
      from candidates x1 join candidates x2 on x1.id < x2.id and x1.name % x2.name
     where x1.merged_into is null and x2.merged_into is null
       and public.co_loc(x1.location) = public.co_loc(x2.location) and public.co_loc(x1.location) <> ''
       and public.co_sq(x1.name) <> public.co_sq(x2.name))
  select p.a, p.b, array_agg(distinct p.r order by p.r), bool_or(p.s)
    from p where not exists (select 1 from co_not_dupes n where n.a = p.a and n.b = p.b)
   group by p.a, p.b;
end $$;
revoke all on function public._co_dup_pairs() from public, anon, authenticated;

create or replace function public.co_candidates() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare dups bigint[];
begin
  perform public.co_require();
  select coalesce(array_agg(distinct x), '{}') into dups from public._co_dup_pairs() d, unnest(array[d.a, d.b]) x;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'loc', c.location, 'email', c.email, 'phone', c.phone,
             'active', c.active, 'poc', c.technical_poc_id, 'rec', c.marketing_poc, 'created', c.created_at::date,
             'n', coalesce(iv.n, 0), 'last', iv.last, 'clients', coalesce(iv.cls, '[]'::jsonb), 'dup', c.id = any(dups),
             'merged', c.merged_into) order by c.name)
      from candidates c
      left join lateral (select count(*) as n, max(x.interview_date) as last, jsonb_agg(distinct x.client_id) as cls
                           from interviews x where x.candidate_id = c.id and x.interview_status <> 'Cancelled') iv on true), '[]'::jsonb);
end $$;

create or replace function public.co_duplicates() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('a', d.a, 'b', d.b, 'reasons', d.reasons, 'strong', d.strong) order by d.strong desc, d.a)
                     from public._co_dup_pairs() d), '[]'::jsonb);
end $$;

-- before a candidate is entered: exact match (same name and country) is blocked, probable ones are shown
create or replace function public.co_check_candidate(p_name text, p_location text default null, p_phone text default null, p_email text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare sq text := public.co_sq(p_name); nk text := public.name_key(p_name); lk text := public.co_loc(p_location);
  pk text := public.phone_key(p_phone); em text := nullif(lower(btrim(coalesce(p_email, ''))), ''); ex jsonb; pr jsonb;
begin
  perform public.co_require();
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'loc', c.location) order by c.id), '[]'::jsonb) into ex
    from candidates c where c.merged_into is null
     and ((nk <> '' and public.name_key(c.name) = nk) or (sq <> '' and public.co_sq(c.name) = sq and public.co_loc(c.location) = lk));
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'loc', c.location,
           'why', case when pk is not null and public.phone_key(c.phone) = pk then 'Same phone'
                       when em is not null and lower(btrim(c.email)) = em then 'Same email'
                       when public.co_sq(c.name) = sq then 'Same name, other country'
                       else 'Similar name' end) order by c.id), '[]'::jsonb) into pr
    from candidates c
   where c.merged_into is null
     and not ((nk <> '' and public.name_key(c.name) = nk) or (sq <> '' and public.co_sq(c.name) = sq and public.co_loc(c.location) = lk))
     and ((pk is not null and public.phone_key(c.phone) = pk) or (em is not null and lower(btrim(c.email)) = em)
          or (sq <> '' and public.co_sq(c.name) = sq) or (nk <> '' and public.name_key(c.name) = nk)
          or (length(sq) >= 5 and similarity(c.name, p_name) >= 0.6));
  return jsonb_build_object('exact', ex, 'probable', pr);
end $$;

create or replace function public.co_add_candidate(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare chk jsonb; r candidates%rowtype; v text := btrim(regexp_replace(coalesce(p ->> 'name', ''), '\s+', ' ', 'g'));
begin
  perform public.co_require();
  if v = '' then raise exception 'Enter the candidate''s name'; end if;
  chk := public.co_check_candidate(v, p ->> 'location', p ->> 'phone', p ->> 'email');
  if jsonb_array_length(chk -> 'exact') > 0 then
    raise exception 'Already in the portal: % (#%)', chk -> 'exact' -> 0 ->> 'name', chk -> 'exact' -> 0 ->> 'id';
  end if;
  begin
    insert into candidates (name, location, phone, email, technical_poc_id, marketing_poc, active)
    values (v, nullif(btrim(p ->> 'location'), ''), nullif(btrim(p ->> 'phone'), ''), nullif(btrim(p ->> 'email'), ''),
            nullif(p ->> 'technical_poc_id', '')::bigint, nullif(btrim(p ->> 'marketing_poc'), ''), true)
    returning * into r;
  exception when unique_violation then
    -- TTOP keeps one record per name (any word order), per email and per phone
    select * into r from candidates x
     where public.name_key(x.name) = public.name_key(v)
        or (public.phone_key(p ->> 'phone') is not null and public.phone_key(x.phone) = public.phone_key(p ->> 'phone'))
        or (coalesce(btrim(p ->> 'email'), '') <> '' and lower(btrim(x.email)) = lower(btrim(p ->> 'email')))
     limit 1;
    raise exception 'Already in the portal: % (#%)%', coalesce(r.name, v), coalesce(r.id::text, '?'),
      case when r.merged_into is not null then ', merged into #' || r.merged_into else '' end;
  end;
  return jsonb_build_object('id', r.id, 'name', r.name, 'probable', chk -> 'probable');
end $$;

create or replace function public.co_update_candidate(p_id bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.co_require();
  update candidates c set
    name = case when p ? 'name' and btrim(coalesce(p ->> 'name', '')) <> '' then btrim(regexp_replace(p ->> 'name', '\s+', ' ', 'g')) else c.name end,
    location = case when p ? 'location' then nullif(btrim(p ->> 'location'), '') else c.location end,
    phone = case when p ? 'phone' then nullif(btrim(p ->> 'phone'), '') else c.phone end,
    email = case when p ? 'email' then nullif(btrim(p ->> 'email'), '') else c.email end,
    technical_poc_id = case when p ? 'technical_poc_id' then nullif(p ->> 'technical_poc_id', '')::bigint else c.technical_poc_id end,
    marketing_poc = case when p ? 'marketing_poc' then nullif(btrim(p ->> 'marketing_poc'), '') else c.marketing_poc end,
    active = case when p ? 'active' then (p ->> 'active')::boolean else c.active end
  where c.id = p_id and c.merged_into is null;
  if not found then raise exception 'Candidate not found'; end if;
end $$;

-- bulk edit: Technical POC, Recruiter POC and status of many candidates (p_dry: only count)
create or replace function public.co_bulk_candidates(p_ids bigint[], p jsonb, p_dry boolean default true) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  perform public.co_require();
  select count(*) into n from candidates c
   where c.id = any(coalesce(p_ids, '{}')) and c.merged_into is null
     and ((p ? 'technical_poc_id' and c.technical_poc_id is distinct from nullif(p ->> 'technical_poc_id', '')::bigint)
       or (p ? 'marketing_poc' and c.marketing_poc is distinct from nullif(btrim(p ->> 'marketing_poc'), ''))
       or (p ? 'active' and c.active is distinct from (p ->> 'active')::boolean));
  if not p_dry and n > 0 then
    perform set_config('app.co_note', 'Bulk edit', true);
    update candidates c set
      technical_poc_id = case when p ? 'technical_poc_id' then nullif(p ->> 'technical_poc_id', '')::bigint else c.technical_poc_id end,
      marketing_poc = case when p ? 'marketing_poc' then nullif(btrim(p ->> 'marketing_poc'), '') else c.marketing_poc end,
      active = case when p ? 'active' then (p ->> 'active')::boolean else c.active end
     where c.id = any(p_ids) and c.merged_into is null
       and ((p ? 'technical_poc_id' and c.technical_poc_id is distinct from nullif(p ->> 'technical_poc_id', '')::bigint)
         or (p ? 'marketing_poc' and c.marketing_poc is distinct from nullif(btrim(p ->> 'marketing_poc'), ''))
         or (p ? 'active' and c.active is distinct from (p ->> 'active')::boolean));
    perform set_config('app.co_note', '', true);
    insert into activity_log (actor_email, action, entity) values (public.co_actor(), format('Coordinator: bulk edit of %s candidate(s)', n), 'candidates');
  end if;
  return jsonb_build_object('count', n, 'dry', p_dry);
end $$;

create or replace function public.co_not_duplicate(p_a bigint, p_b bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.co_require();
  insert into co_not_dupes (a, b, by) values (least(p_a, p_b), greatest(p_a, p_b), public.co_actor()) on conflict do nothing;
end $$;

-- one candidate's timeline: every change, interview, closure, incentive and merge
create or replace function public.co_candidate_history(p_id bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare c candidates%rowtype;
begin
  perform public.co_require();
  select * into c from candidates where id = p_id;
  if not found then raise exception 'Candidate not found'; end if;
  return jsonb_build_object(
    'candidate', to_jsonb(c) || jsonb_build_object('poc_name', (select name from team_members where id = c.technical_poc_id)),
    'log', coalesce((select jsonb_agg(jsonb_build_object('at', a.at, 'actor', a.actor, 'entity', a.entity, 'id', a.entity_id,
             'action', a.action, 'changes', a.changes, 'note', a.note) order by a.at desc, a.id desc)
             from (select * from audit_log where candidate_id = p_id order by at desc, id desc limit 400) a), '[]'::jsonb),
    'interviews', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'date', x.interview_date, 'time', to_char(x.interview_time, 'HH24:MI'),
             'client', cl.name, 'round', x.round, 'status', x.interview_status, 'td', x.tool_drive, 'backfilled', x.backfilled,
             'placement', x.placement_status, 'flags', x.co_flags, 'created', x.created_at) order by x.sort_key nulls last, x.id)
             from interviews x join clients cl on cl.id = x.client_id where x.candidate_id = p_id), '[]'::jsonb),
    'closures', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'client', cl.name, 'month', k.closer_month, 'date', k.closure_date,
             'round', k.round_placed, 'td', coalesce((select name from team_members where id = k.tool_drive_member_id), k.tool_drive),
             'salary', k.salary) order by k.closer_month)
             from closers k join clients cl on cl.id = k.client_id where k.candidate_id = p_id), '[]'::jsonb),
    'incentives', coalesce((select jsonb_agg(jsonb_build_object('id', y.id, 'client', cl.name, 'label', y.round_label, 'type', y.incentive_type,
             'who', y.recipient_name, 'amount', y.amount, 'date', y.event_date, 'status', y.status) order by y.event_date, y.id)
             from incentives y join clients cl on cl.id = y.client_id where y.candidate_id = p_id), '[]'::jsonb),
    'merges', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'from', m.from_id, 'into', m.into_id, 'at', m.at, 'by', m.by,
             'undone', m.undone_at, 'fromName', m.from_before ->> 'name') order by m.at desc)
             from co_merges m where m.from_id = p_id or m.into_id = p_id), '[]'::jsonb));
end $$;

-- merge two candidate records: p_keep picks the POCs ({"technical_poc_id": "from"|"into", "marketing_poc": "from"|"into"})
create or replace function public.co_merge_candidates(p_from bigint, p_into bigint, p_keep jsonb default '{}', p_dry boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare f candidates%rowtype; t candidates%rowtype; r record; n int; x jsonb; mid bigint;
  counts jsonb := '{}'::jsonb; v_moved jsonb := '{}'::jsonb; dups jsonb; blk jsonb := '[]'::jsonb; twice jsonb := '[]'::jsonb;
  v_cancel jsonb := '[]'::jsonb; v_repoint jsonb := '[]'::jsonb; v_removed jsonb := '[]'::jsonb; d record;
begin
  perform public.co_require();
  if p_from is null or p_into is null or p_from = p_into then raise exception 'Choose two different candidates'; end if;
  select * into f from candidates where id = p_from for update;
  select * into t from candidates where id = p_into for update;
  if f.id is null or t.id is null then raise exception 'Candidate not found'; end if;
  if f.merged_into is not null or t.merged_into is not null then raise exception 'One of them is already merged'; end if;

  -- the same call recorded under both records: one copy stays (the one with a Tool Drive person), the other is Cancelled
  select coalesce(jsonb_agg(jsonb_build_object('keep', z.keep, 'drop', z.drp, 'client', z.client_id, 'round', z.round,
                                               'date', z.interview_date, 'time', z.interview_time)), '[]'::jsonb) into dups
    from (select a.client_id, a.round, a.interview_date, a.interview_time,
                 case when a.tool_drive_member_id is not null and b.tool_drive_member_id is null then a.id else b.id end as keep,
                 case when a.tool_drive_member_id is not null and b.tool_drive_member_id is null then b.id else a.id end as drp
            from interviews a join interviews b
              on b.candidate_id = t.id and a.client_id = b.client_id and a.round = b.round
             and b.interview_status not in ('Rescheduled', 'Cancelled')
             and ((a.interview_status = 'Date Pending' and b.interview_status = 'Date Pending')
               or (a.interview_status <> 'Date Pending' and b.interview_status <> 'Date Pending'
                   and a.interview_date = b.interview_date and a.interview_time = b.interview_time))
           where a.candidate_id = f.id and a.interview_status not in ('Rescheduled', 'Cancelled')) z;

  -- the same incentive under both records: the same person and amount -> it is kept once (a paid one first);
  -- different people or amounts -> nothing is merged, fix it by hand first
  for r in select a.id as aid, b.id as bid, a.status as ast, b.status as bst, a.approval_status as aap, b.approval_status as bap,
                  a.reviewed_by as arv, b.reviewed_by as brv, a.recipient_name as aw, b.recipient_name as bw, a.amount as aa, b.amount as ba,
                  a.round_label, a.incentive_type, a.client_id
             from incentives a join incentives b on b.candidate_id = t.id and a.client_id = b.client_id
              and a.round_label = b.round_label and a.incentive_type = b.incentive_type
            where a.candidate_id = f.id loop
    if lower(btrim(r.aw)) = lower(btrim(r.bw)) and r.aa = r.ba and (r.ast = 'Pending' and r.aap <> 'Pending Approval' and r.arv is null) then
      twice := twice || jsonb_build_array(jsonb_build_object('remove', r.aid, 'keep', r.bid, 'label', r.round_label, 'who', r.aw, 'amount', r.aa));
    elsif lower(btrim(r.aw)) = lower(btrim(r.bw)) and r.aa = r.ba and (r.bst = 'Pending' and r.bap <> 'Pending Approval' and r.brv is null) then
      twice := twice || jsonb_build_array(jsonb_build_object('remove', r.bid, 'keep', r.aid, 'label', r.round_label, 'who', r.aw, 'amount', r.aa));
    else
      blk := blk || jsonb_build_array(jsonb_build_object('kind', 'incentive', 'label', r.round_label, 'type', r.incentive_type,
                                                         'ids', jsonb_build_array(r.aid, r.bid), 'who', jsonb_build_array(r.aw, r.bw)));
    end if;
  end loop;
  select blk || coalesce(jsonb_agg(jsonb_build_object('kind', 'closure', 'client', a.client_id, 'ids', jsonb_build_array(a.id, b.id))), '[]'::jsonb)
    into blk from closers a join closers b on b.candidate_id = t.id and a.client_id = b.client_id where a.candidate_id = f.id;
  select blk || coalesce(jsonb_agg(jsonb_build_object('kind', 'assessment', 'ids', jsonb_build_array(a.id, b.id))), '[]'::jsonb)
    into blk from assessments a join assessments b on b.candidate_id = t.id
     and lower(btrim(a.type)) = lower(btrim(b.type)) and lower(btrim(a.tech_role)) = lower(btrim(b.tech_role))
     and a.assessment_date = b.assessment_date and a.client_id is not distinct from b.client_id
   where a.candidate_id = f.id;

  -- rows that move, per table
  for r in select c.conrelid::regclass as tbl, a.attname as col
             from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
            where c.contype = 'f' and c.confrelid = 'public.candidates'::regclass and array_length(c.conkey, 1) = 1
              and c.conrelid <> 'public.candidates'::regclass loop
    execute format('select count(*) from %s where %I = $1', r.tbl, r.col) into n using f.id;
    if n > 0 then counts := counts || jsonb_build_object(r.tbl::text, n); end if;
  end loop;

  if p_dry or jsonb_array_length(blk) > 0 then
    return jsonb_build_object('dry', true, 'from', jsonb_build_object('id', f.id, 'name', f.name), 'into', jsonb_build_object('id', t.id, 'name', t.name),
      'moved', counts, 'duplicates', dups, 'twice', twice, 'blocked', blk);
  end if;

  perform set_config('app.co_freeze', 'on', true);
  perform set_config('app.co_note', format('Merge: #%s %s into #%s %s', f.id, f.name, t.id, t.name), true);
  insert into co_merges (from_id, into_id, into_before, from_before, by) values (f.id, t.id, to_jsonb(t), to_jsonb(f), public.co_actor())
  returning id into mid;

  -- ids of every row that moves (collected first: moving interviews also moves their incentives)
  for r in select c.conrelid::regclass as tbl, a.attname as col
             from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
            where c.contype = 'f' and c.confrelid = 'public.candidates'::regclass and array_length(c.conkey, 1) = 1
              and c.conrelid <> 'public.candidates'::regclass loop
    if exists (select 1 from pg_attribute where attrelid = r.tbl and attname = 'id' and not attisdropped) then
      execute format('select coalesce(jsonb_agg(id), ''[]''::jsonb) from %s where %I = $1', r.tbl, r.col) into x using f.id;
      if jsonb_array_length(x) > 0 then v_moved := v_moved || jsonb_build_object(r.tbl::text, jsonb_build_object('col', r.col, 'ids', x)); end if;
    end if;
  end loop;

  -- 1. the same incentive twice: the extra copy is removed (kept in co_merges for unmerge)
  for d in select (e ->> 'remove')::bigint as rid from jsonb_array_elements(twice) e loop
    select v_removed || jsonb_build_array(to_jsonb(y)) into v_removed from incentives y where y.id = d.rid;
    delete from incentives where id = d.rid;
  end loop;
  -- 2. one copy of each double call: the other is Cancelled, its incentives point at the kept one
  for d in select (e ->> 'keep')::bigint as keep, (e ->> 'drop')::bigint as drp from jsonb_array_elements(dups) e loop
    select v_repoint || coalesce(jsonb_agg(jsonb_build_array(y.id, y.interview_id)), '[]'::jsonb) into v_repoint from incentives y where y.interview_id = d.drp;
    update incentives set interview_id = d.keep where interview_id = d.drp;
    select v_cancel || jsonb_build_array(jsonb_build_object('id', y.id, 'status', y.interview_status, 'notes', y.notes)) into v_cancel
      from interviews y where y.id = d.drp;
    update interviews set interview_status = 'Cancelled',
           notes = concat_ws(E'\n', nullif(notes, ''), format('Duplicate of interview #%s (candidate records merged)', d.keep))
     where id = d.drp;
  end loop;
  -- 3. move every row to the kept record
  for r in select c.conrelid::regclass as tbl, a.attname as col
             from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
            where c.contype = 'f' and c.confrelid = 'public.candidates'::regclass and array_length(c.conkey, 1) = 1
              and c.conrelid <> 'public.candidates'::regclass loop
    execute format('update %s set %I = $1 where %I = $2', r.tbl, r.col, r.col) using t.id, f.id;
  end loop;
  -- 4. the POCs the coordinator picked; empty details are filled from the other record
  --    (email and phone are unique in TTOP: the archived record gives them up first)
  update candidates set email = case when coalesce(btrim(t.email), '') = '' then null else email end,
                        phone = case when coalesce(btrim(t.phone), '') = '' then null else phone end
   where id = f.id;
  update candidates set
    technical_poc_id = case when p_keep ->> 'technical_poc_id' = 'from' then f.technical_poc_id else t.technical_poc_id end,
    marketing_poc = case when p_keep ->> 'marketing_poc' = 'from' then f.marketing_poc else t.marketing_poc end,
    location = coalesce(nullif(btrim(t.location), ''), f.location),
    phone = coalesce(nullif(btrim(t.phone), ''), f.phone),
    email = coalesce(nullif(btrim(t.email), ''), f.email),
    active = t.active or f.active
   where id = t.id;
  -- 5. the other record is archived, never deleted
  update candidates set merged_into = t.id, archived_at = now(), active = false where id = f.id;
  update co_merges set moved = v_moved, cancelled = v_cancel, repointed = v_repoint, removed = v_removed where id = mid;
  insert into audit_log (actor, entity, entity_id, candidate_id, action, changes, note)
  values (public.co_actor(), 'candidates', t.id, t.id, 'merge', jsonb_build_object('merged', jsonb_build_array(f.id, f.name), 'merge_id', mid), null),
         (public.co_actor(), 'candidates', f.id, f.id, 'merge', jsonb_build_object('merged_into', jsonb_build_array(t.id, t.name), 'merge_id', mid), null);
  insert into activity_log (actor_email, action, entity, entity_id)
  values (public.co_actor(), format('Coordinator: merged candidate %s (#%s) into %s (#%s)', f.name, f.id, t.name, t.id), 'candidates', t.id);
  perform set_config('app.co_freeze', '', true);
  perform set_config('app.co_note', '', true);
  return jsonb_build_object('dry', false, 'mergeId', mid, 'from', jsonb_build_object('id', f.id, 'name', f.name), 'into', jsonb_build_object('id', t.id, 'name', t.name),
    'moved', counts, 'duplicates', dups, 'twice', twice, 'blocked', blk);
end $$;

-- undo a merge (within 7 days): rows go back, cancelled duplicate calls and removed incentives come back
create or replace function public.co_unmerge(p_merge bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare m co_merges%rowtype; k text; v jsonb; e jsonb; b jsonb;
begin
  perform public.co_require();
  select * into m from co_merges where id = p_merge for update;
  if not found then raise exception 'Merge not found'; end if;
  if m.undone_at is not null then raise exception 'This merge was already undone'; end if;
  if m.at < now() - interval '7 days' then raise exception 'Unmerge is only possible within 7 days of the merge'; end if;
  if exists (select 1 from co_merges x where x.id > m.id and x.undone_at is null and (x.from_id in (m.into_id, m.from_id) or x.into_id = m.from_id)) then
    raise exception 'Undo the later merge of these candidates first';
  end if;
  perform set_config('app.co_freeze', 'on', true);
  perform set_config('app.co_note', format('Unmerge #%s', m.id), true);
  b := m.into_before;
  update candidates set technical_poc_id = nullif(b ->> 'technical_poc_id', '')::bigint, marketing_poc = b ->> 'marketing_poc',
         location = b ->> 'location', phone = b ->> 'phone', email = b ->> 'email', active = coalesce((b ->> 'active')::boolean, true)
   where id = m.into_id;
  update candidates set merged_into = null, archived_at = null, active = coalesce((m.from_before ->> 'active')::boolean, true),
         email = m.from_before ->> 'email', phone = m.from_before ->> 'phone'
   where id = m.from_id;
  for k, v in select * from jsonb_each(m.moved) loop
    execute format('update %s set %I = $1 where %I = $2 and id in (select (jsonb_array_elements_text($3))::bigint)', k, v ->> 'col', v ->> 'col')
      using m.from_id, m.into_id, v -> 'ids';
  end loop;
  for e in select * from jsonb_array_elements(m.cancelled) loop
    update interviews set interview_status = e ->> 'status', notes = e ->> 'notes' where id = (e ->> 'id')::bigint;
  end loop;
  for e in select * from jsonb_array_elements(m.repointed) loop
    update incentives set interview_id = (e ->> 1)::bigint where id = (e ->> 0)::bigint;
  end loop;
  for e in select * from jsonb_array_elements(m.removed) loop
    insert into incentives overriding system value select * from jsonb_populate_record(null::incentives, e) on conflict do nothing;
  end loop;
  update co_merges set undone_at = now(), undone_by = public.co_actor() where id = m.id;
  insert into audit_log (actor, entity, entity_id, candidate_id, action, changes)
  values (public.co_actor(), 'candidates', m.into_id, m.into_id, 'unmerge', jsonb_build_object('merge_id', m.id, 'restored', m.from_id)),
         (public.co_actor(), 'candidates', m.from_id, m.from_id, 'unmerge', jsonb_build_object('merge_id', m.id));
  perform set_config('app.co_freeze', '', true);
  perform set_config('app.co_note', '', true);
  return jsonb_build_object('ok', true, 'restored', m.from_id);
end $$;

create or replace function public.co_recent_merges() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'from', m.from_id, 'fromName', m.from_before ->> 'name', 'into', m.into_id,
           'intoName', (select name from candidates where id = m.into_id), 'at', m.at, 'by', m.by, 'undone', m.undone_at,
           'canUndo', m.undone_at is null and m.at > now() - interval '7 days') order by m.at desc)
           from co_merges m where m.at > now() - interval '30 days'), '[]'::jsonb);
end $$;

-- earlier rounds missing for a round: Round N needs Rounds 1..N-1; Final needs Round 1 and no gaps
create or replace function public.co_missing_rounds(p_cand bigint, p_client bigint, p_round text) returns text[]
language plpgsql stable security definer set search_path = public as $$
declare need int; have int[];
begin
  select coalesce(array_agg(distinct x.round_rank), '{}') into have from interviews x
   where x.candidate_id = p_cand and x.client_id = p_client and x.interview_status <> 'Cancelled' and x.round <> 'Loop';
  need := case when p_round ~ '^Round [0-9]+$' then substring(p_round from '[0-9]+')::int - 1
               when p_round = 'Final' then greatest(1, coalesce((select max(h) from unnest(have) h where h between 1 and 98), 0))
               else 0 end;
  return array(select 'Round ' || g from generate_series(1, need) g where not (g = any(have)) order by g);
end $$;

-- what is on record for a candidate with a client (validation before adding a call)
create or replace function public.co_candidate_rounds(p_cand bigint, p_client_name text, p_round text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare cl bigint;
begin
  perform public.co_require();
  cl := public.co_client_id(p_client_name, false);
  return jsonb_build_object('clientId', cl,
    'calls', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'round', x.round, 'date', x.interview_date, 'time', to_char(x.interview_time, 'HH24:MI'),
               'status', x.interview_status, 'td', x.tool_drive, 'backfilled', x.backfilled) order by x.round_rank, x.sort_key)
               from interviews x where cl is not null and x.candidate_id = p_cand and x.client_id = cl), '[]'::jsonb),
    'missing', case when cl is null or p_round is null then
                    to_jsonb(array(select 'Round ' || g from generate_series(1, case when p_round ~ '^Round [0-9]+$' then substring(p_round from '[0-9]+')::int - 1
                                                                                when p_round = 'Final' then 1 else 0 end) g))
               else to_jsonb(public.co_missing_rounds(p_cand, cl, p_round)) end);
end $$;

create or replace function public._co_interview_json(x interviews) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', x.id, 'cand', x.candidate_id, 'candName', c.name, 'loc', c.location, 'client', x.client_id, 'clientName', cl.name,
    'role', x.role, 'callType', x.call_type, 'date', x.interview_date, 'time', to_char(x.interview_time, 'HH24:MI'), 'dur', x.duration_minutes,
    'round', x.round, 'team', coalesce(x.call_team, tm.call_pilot_team), 'td', x.tool_drive, 'tdId', x.tool_drive_member_id,
    'flags', x.co_flags, 'status', x.interview_status, 'backfilled', x.backfilled, 'placement', x.placement_status,
    'notes', x.notes, 'created', x.created_at)
  from candidates c, clients cl left join team_members tm on tm.id = x.tool_drive_member_id
  where c.id = x.candidate_id and cl.id = x.client_id $$;
revoke all on function public._co_interview_json(interviews) from public, anon, authenticated;

-- interviews of a date range (p_status 'Date Pending': every Date Pending interview, any date;
-- p_status 'Missing rounds': calls whose earlier rounds are not on record)
create or replace function public.co_interviews(p_from date, p_to date, p_status text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  if p_status = 'Date Pending' then
    return coalesce((select jsonb_agg(public._co_interview_json(x) order by x.interview_date nulls first, x.id)
                       from interviews x where x.interview_status = 'Date Pending'), '[]'::jsonb);
  elsif p_status = 'Missing rounds' then
    return coalesce((select jsonb_agg(public._co_interview_json(x) || jsonb_build_object('missing', to_jsonb(public.co_missing_rounds(x.candidate_id, x.client_id, x.round)))
                       order by x.sort_key desc)
                       from interviews x
                      where x.interview_status not in ('Cancelled', 'Rescheduled') and x.round <> 'Loop' and x.round_rank > 1
                        and x.interview_date between coalesce(p_from, public.co_today() - 30) and coalesce(p_to, public.co_today() + 60)
                        and cardinality(public.co_missing_rounds(x.candidate_id, x.client_id, x.round)) > 0), '[]'::jsonb);
  end if;
  return coalesce((select jsonb_agg(public._co_interview_json(x) order by x.sort_key, x.id)
                     from interviews x where x.interview_date between p_from and p_to
                      and (p_status is null or p_status = '' or x.interview_status = p_status)), '[]'::jsonb);
end $$;

-- save calls (manual Add, Paste & Import, Complete from Date Pending, Backfilled earlier rounds).
-- One row: {candidate_id | new_candidate:{name, location}, client, role, call_type, date, time, duration, round,
--           team, td_member_id | td_name, flags[], backfilled, pending_id, notes}
create or replace function public.co_save_interviews(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; i int := 0; out jsonb := '[]'::jsonb; cid bigint; clid bigint; rd text; dt date; tm time; st text; tdid bigint; tdn text;
  ex interviews%rowtype; newid bigint; chk jsonb; fl text[]; act text; bf boolean;
begin
  perform public.co_require();
  -- Backfilled rounds first (lowest round first), so the live call meets its history
  for r in select e from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) with ordinality as z(e, o)
            order by coalesce((z.e ->> 'backfilled')::boolean, false) desc,
                     case when z.e ->> 'round' = 'Final' then 99 else coalesce(substring(z.e ->> 'round' from '[0-9]+')::int, 0) end, z.o loop
    i := i + 1;
    begin
      cid := nullif(r ->> 'candidate_id', '')::bigint;
      fl := array(select jsonb_array_elements_text(coalesce(r -> 'flags', '[]'::jsonb)));
      if cid is null and r ? 'new_candidate' then
        chk := public.co_check_candidate(r -> 'new_candidate' ->> 'name', r -> 'new_candidate' ->> 'location');
        -- the exact record already exists (same name and country, or the very same name): use it
        cid := coalesce((chk -> 'exact' -> 0 ->> 'id')::bigint,
                        (select coalesce(x.merged_into, x.id) from candidates x
                          where public.name_key(x.name) = public.name_key(r -> 'new_candidate' ->> 'name') limit 1));
        if cid is null then
          insert into candidates (name, location, technical_poc_id, active)
          values (btrim(regexp_replace(r -> 'new_candidate' ->> 'name', '\s+', ' ', 'g')), nullif(btrim(r -> 'new_candidate' ->> 'location'), ''),
                  nullif(r -> 'new_candidate' ->> 'technical_poc_id', '')::bigint, true)
          returning id into cid;
          if not ('record_not_listed' = any(fl)) then fl := array_append(fl, 'record_not_listed'::text); end if;
        end if;
      end if;
      if cid is null or not exists (select 1 from candidates where id = cid and merged_into is null) then raise exception 'Candidate not found'; end if;
      clid := coalesce(nullif(r ->> 'client_id', '')::bigint, public.co_client_id(r ->> 'client', true));
      if clid is null then raise exception 'Client is missing'; end if;
      rd := coalesce(nullif(btrim(r ->> 'round'), ''), 'Round 1');
      if rd !~ '^(Round [1-9][0-9]?|Final|Loop)$' then raise exception 'Round must be Round 1, Round 2, ... Final or Loop'; end if;
      dt := nullif(r ->> 'date', '')::date;
      tm := nullif(r ->> 'time', '')::time;
      bf := coalesce((r ->> 'backfilled')::boolean, false);
      st := case when dt is null or tm is null then 'Date Pending' when bf or dt < public.co_today() then 'Completed' else 'Scheduled' end;
      tdid := nullif(r ->> 'td_member_id', '')::bigint;
      tdn := nullif(btrim(coalesce(r ->> 'td_name', '')), '');
      if tdid is null and tdn is not null then tdid := public.cp_match_member(tdn); end if;
      if tdid is not null then tdn := (select name from team_members where id = tdid); end if;
      act := 'added'; newid := null;
      -- already recorded: same candidate, client, round, date and time
      select * into ex from interviews x where x.candidate_id = cid and x.client_id = clid and x.round = rd
         and x.interview_status not in ('Rescheduled', 'Cancelled')
         and ((st = 'Date Pending' and x.interview_status = 'Date Pending')
           or (st <> 'Date Pending' and x.interview_date = dt and x.interview_time = tm))
       limit 1;
      if found then
        newid := ex.id; act := 'exists';
      else
        -- a Date Pending call of the same round gets its date and time
        select * into ex from interviews x where x.candidate_id = cid and x.client_id = clid and x.round = rd and x.interview_status = 'Date Pending' limit 1;
        if found and st <> 'Date Pending' then
          update interviews set interview_date = dt, interview_time = tm, interview_status = st,
                 tool_drive = coalesce(tdn, tool_drive), tool_drive_member_id = coalesce(tdid, tool_drive_member_id),
                 call_type = coalesce(nullif(r ->> 'call_type', ''), call_type), call_team = coalesce(nullif(r ->> 'team', ''), call_team),
                 duration_minutes = coalesce(nullif(r ->> 'duration', '')::int, duration_minutes),
                 role = coalesce(nullif(btrim(r ->> 'role'), ''), role), co_flags = array(select distinct u from unnest(co_flags || fl) u)
           where id = ex.id;
          newid := ex.id; act := 'updated';
        else
          insert into interviews (candidate_id, client_id, role, interview_date, interview_time, duration_minutes, round, source,
                                  interview_status, tool_drive, tool_drive_member_id, call_type, call_team, co_flags, backfilled,
                                  notes, sheet_date, prep_status)
          values (cid, clid, nullif(btrim(r ->> 'role'), ''), dt, tm, coalesce(nullif(r ->> 'duration', '')::int, 60), rd, 'Direct',
                  st, tdn, tdid, nullif(r ->> 'call_type', ''), nullif(r ->> 'team', ''), fl, bf,
                  nullif(btrim(concat_ws(' · ', nullif(r ->> 'notes', ''), case when bf then 'Backfilled (history only)' end)), ''),
                  public.co_today(), 'Pending')
          returning id into newid;
        end if;
      end if;
      if nullif(r ->> 'pending_id', '') is not null then
        update co_pending set status = 'completed', interview_id = newid, candidate_id = cid, closed_at = now(), closed_by = public.co_actor()
         where id = (r ->> 'pending_id')::bigint;
      end if;
      out := out || jsonb_build_array(jsonb_build_object('key', r -> 'key', 'ok', true, 'id', newid, 'action', act, 'candidate_id', cid,
               'missing', to_jsonb(public.co_missing_rounds(cid, clid, rd))));
    exception when others then
      out := out || jsonb_build_array(jsonb_build_object('key', r -> 'key', 'ok', false, 'error', sqlerrm));
    end;
  end loop;
  if i > 0 then
    insert into activity_log (actor_email, action, entity)
    values (public.co_actor(), format('Coordinator: %s call(s) saved', (select count(*) from jsonb_array_elements(out) e where (e ->> 'ok')::boolean and e ->> 'action' <> 'exists')), 'interviews');
  end if;
  return out;
end $$;

-- edit any field of an interview; changing the Tool Drive person moves the incentive (logged; blocked in a closed month)
create or replace function public.co_update_interview(p_id bigint, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare x interviews%rowtype; clid bigint; tdid bigint; tdn text; dt date; tm time; st text;
begin
  perform public.co_require();
  select * into x from interviews where id = p_id for update;
  if not found then raise exception 'Interview not found'; end if;
  clid := case when p ? 'client' then public.co_client_id(p ->> 'client', true) else x.client_id end;
  if p ? 'td_member_id' or p ? 'td_name' then
    tdid := nullif(p ->> 'td_member_id', '')::bigint;
    tdn := nullif(btrim(coalesce(p ->> 'td_name', '')), '');
    if tdid is null and tdn is not null then tdid := public.cp_match_member(tdn); end if;
    if tdid is not null then tdn := (select name from team_members where id = tdid); end if;
  else tdid := x.tool_drive_member_id; tdn := x.tool_drive;
  end if;
  dt := case when p ? 'date' then nullif(p ->> 'date', '')::date else x.interview_date end;
  tm := case when p ? 'time' then nullif(p ->> 'time', '')::time else x.interview_time end;
  st := case when p ? 'status' then p ->> 'status' else x.interview_status end;
  if st = 'Date Pending' and dt is not null and tm is not null and not (p ? 'status') then
    st := case when dt < public.co_today() then 'Completed' else 'Scheduled' end;
  end if;
  update interviews set
    candidate_id = case when p ? 'candidate_id' then (p ->> 'candidate_id')::bigint else candidate_id end,
    client_id = clid,
    role = case when p ? 'role' then nullif(btrim(p ->> 'role'), '') else role end,
    call_type = case when p ? 'call_type' then nullif(p ->> 'call_type', '') else call_type end,
    interview_date = dt, interview_time = tm,
    duration_minutes = case when p ? 'duration' then coalesce(nullif(p ->> 'duration', '')::int, 60) else duration_minutes end,
    round = case when p ? 'round' then p ->> 'round' else round end,
    call_team = case when p ? 'team' then nullif(p ->> 'team', '') else call_team end,
    tool_drive = tdn, tool_drive_member_id = tdid,
    co_flags = case when p ? 'flags' then array(select jsonb_array_elements_text(p -> 'flags')) else co_flags end,
    interview_status = st,
    backfilled = case when p ? 'backfilled' then (p ->> 'backfilled')::boolean else backfilled end,
    placement_status = case when p ? 'placement' then nullif(p ->> 'placement', '') else placement_status end,
    notes = case when p ? 'notes' then nullif(p ->> 'notes', '') else notes end
  where id = p_id;
  return (select public._co_interview_json(y) from interviews y where y.id = p_id);
end $$;

-- Date Pending queue: Tool Drive list lines without interview details (and unsaved lines)
create or replace function public.co_pending_add(p_rows jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  perform public.co_require();
  insert into co_pending (list_date, candidate_name, country, call_time, team, td_name, td_member_id, flags, raw, candidate_id, reason, created_by)
  select coalesce(nullif(e ->> 'date', '')::date, public.co_today()), btrim(e ->> 'name'), nullif(e ->> 'country', ''), nullif(e ->> 'time', '')::time,
         nullif(e ->> 'team', ''), nullif(e ->> 'td_name', ''),
         coalesce(nullif(e ->> 'td_member_id', '')::bigint, public.cp_match_member(nullif(e ->> 'td_name', ''))),
         array(select jsonb_array_elements_text(coalesce(e -> 'flags', '[]'::jsonb))), e ->> 'raw', nullif(e ->> 'candidate_id', '')::bigint,
         coalesce(nullif(e ->> 'reason', ''), 'Details missing'), public.co_actor()
    from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) e
   where btrim(coalesce(e ->> 'name', '')) <> ''
     and not exists (select 1 from co_pending q where q.status = 'open' and q.list_date = coalesce(nullif(e ->> 'date', '')::date, public.co_today())
                       and public.co_sq(q.candidate_name) = public.co_sq(e ->> 'name') and q.call_time is not distinct from nullif(e ->> 'time', '')::time);
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.co_pending_list() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'date', q.list_date, 'name', q.candidate_name, 'country', q.country,
           'time', to_char(q.call_time, 'HH24:MI'), 'team', q.team, 'td', coalesce((select name from team_members where id = q.td_member_id), q.td_name),
           'tdId', q.td_member_id, 'flags', q.flags, 'raw', q.raw, 'candidateId', q.candidate_id, 'reason', q.reason, 'created', q.created_at)
           order by q.list_date, q.call_time nulls last, q.id) from co_pending q where q.status = 'open'), '[]'::jsonb);
end $$;

create or replace function public.co_pending_dismiss(p_id bigint, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.co_require();
  update co_pending set status = 'dismissed', note = nullif(btrim(coalesce(p_note, '')), ''), closed_at = now(), closed_by = public.co_actor()
   where id = p_id and status = 'open';
end $$;

-- the login popup
create or replace function public.co_alerts() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d0 date := public.co_today();
begin
  perform public.co_require();
  return jsonb_build_object(
    'duplicates', (select count(*) from public._co_dup_pairs()),
    'pendingOld', (select count(*) from co_pending q where q.status = 'open' and q.list_date < d0)
                + (select count(*) from interviews x where x.interview_status = 'Date Pending' and coalesce(x.interview_date, x.created_at::date) < d0),
    'pendingToday', (select count(*) from co_pending q where q.status = 'open' and q.list_date >= d0),
    'missingRounds', (select count(*) from interviews x
                       where x.interview_status not in ('Cancelled', 'Rescheduled') and x.round <> 'Loop' and x.round_rank > 1
                         and x.interview_date between d0 - 30 and d0 + 60
                         and cardinality(public.co_missing_rounds(x.candidate_id, x.client_id, x.round)) > 0),
    'closuresIncomplete', (select count(*) from closers k
                            where (coalesce(btrim(k.tool_drive), '') = '' and k.tool_drive_member_id is null) or k.round_placed is null));
end $$;

-- ---------- Closures ----------
-- last live round with the client: the round placed and its Tool Drive person
create or replace function public.co_closure_prefill(p_rows jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((
    select jsonb_agg(jsonb_build_object('key', e -> 'key', 'clientId', cl.cid,
             'round', s.round, 'tdId', s.tool_drive_member_id, 'td', coalesce((select name from team_members where id = s.tool_drive_member_id), s.tool_drive),
             'date', s.interview_date, 'calls', (select count(*) from interviews y where y.candidate_id = (e ->> 'candidate_id')::bigint),
             'existing', (select k.id from closers k where k.candidate_id = (e ->> 'candidate_id')::bigint and k.client_id = cl.cid)))
      from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) e
      cross join lateral (select coalesce(nullif(e ->> 'client_id', '')::bigint, public.co_client_id(e ->> 'client', false)) as cid) cl
      left join lateral (select x.round, x.tool_drive, x.tool_drive_member_id, x.interview_date from interviews x
                          where x.candidate_id = (e ->> 'candidate_id')::bigint and x.client_id = cl.cid
                            and x.interview_status not in ('Cancelled', 'Date Pending', 'Rescheduled') and x.round <> 'Loop'
                          order by x.round_rank desc, x.sort_key desc limit 1) s on true), '[]'::jsonb);
end $$;

create or replace function public.co_closures(p_month date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'cand', k.candidate_id, 'candName', c.name, 'client', k.client_id, 'clientName', cl.name,
           'parent', k.parent_company, 'role', k.role, 'salary', k.salary, 'amount', k.salary_amount, 'currency', k.salary_currency,
           'unit', k.salary_unit, 'salaryOk', k.salary_ok, 'round', k.round_placed, 'tdId', k.tool_drive_member_id,
           'td', coalesce((select name from team_members where id = k.tool_drive_member_id), k.tool_drive), 'date', k.closure_date,
           'month', k.closer_month, 'pocHere', k.poc_here, 'pocName', (select name from team_members where id = c.technical_poc_id),
           'incentives', coalesce((select jsonb_agg(jsonb_build_object('id', y.id, 'type', y.incentive_type, 'who', y.recipient_name, 'amount', y.amount,
                           'status', y.status, 'date', y.event_date) order by y.id)
                           from incentives y where y.candidate_id = k.candidate_id and y.client_id = k.client_id and y.incentive_type like 'Final + Placed%'), '[]'::jsonb))
           order by k.closure_date, c.name)
           from closers k join candidates c on c.id = k.candidate_id join clients cl on cl.id = k.client_id
          where p_month is null or k.closer_month = date_trunc('month', p_month)::date), '[]'::jsonb);
end $$;

-- every placement incentive of a candidate, after a closure changes (Technical POC once per candidate)
create or replace function public._co_recalc_placements(p_cand bigint) returns void
language plpgsql security definer set search_path = public as $$
declare k record; r bigint;
begin
  for r in select id from interviews where candidate_id = p_cand and interview_date is not null order by sort_key loop
    perform public.generate_incentives(r);
  end loop;
  for k in select * from closers where candidate_id = p_cand loop
    perform public._placement_incentives(k.candidate_id, k.client_id, k.tool_drive,
            coalesce(k.closure_date, (k.closer_month + interval '1 month' - interval '1 day')::date), null, true);
  end loop;
end $$;
revoke all on function public._co_recalc_placements(bigint) from public, anon, authenticated;

-- add or change closures of a month. One row: {candidate_id, client | client_id, parent_company, role, salary, salary_amount,
-- salary_currency, salary_unit, salary_ok, round_placed, td_member_id | td_name, closure_date, poc_here}
create or replace function public.co_save_closures(p_month date, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; out jsonb := '[]'::jsonb; cid bigint; clid bigint; m date := date_trunc('month', p_month)::date; tdid bigint; tdn text;
  cd date; rp text; iid bigint; kid bigint;
begin
  perform public.co_require();
  if p_month is null then raise exception 'Choose the month'; end if;
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    begin
      cid := nullif(r ->> 'candidate_id', '')::bigint;
      if cid is null or not exists (select 1 from candidates where id = cid and merged_into is null) then raise exception 'Candidate not found'; end if;
      clid := coalesce(nullif(r ->> 'client_id', '')::bigint, public.co_client_id(r ->> 'client', true));
      if clid is null then raise exception 'Client is missing'; end if;
      tdid := nullif(r ->> 'td_member_id', '')::bigint;
      tdn := nullif(btrim(coalesce(r ->> 'td_name', '')), '');
      if tdid is null and tdn is not null then tdid := public.cp_match_member(tdn); end if;
      if tdid is not null then tdn := (select name from team_members where id = tdid); end if;
      cd := coalesce(nullif(r ->> 'closure_date', '')::date, (m + interval '1 month' - interval '1 day')::date);
      rp := nullif(btrim(coalesce(r ->> 'round_placed', '')), '');
      insert into closers (candidate_id, client_id, closer_month, role, salary, tool_drive, tool_drive_member_id, closure_date, round_placed,
                           salary_amount, salary_currency, salary_unit, salary_ok, parent_company, poc_here)
      values (cid, clid, m, nullif(btrim(r ->> 'role'), ''), nullif(btrim(r ->> 'salary'), ''), tdn, tdid, cd, rp,
              nullif(r ->> 'salary_amount', '')::numeric, nullif(r ->> 'salary_currency', ''), nullif(r ->> 'salary_unit', ''),
              nullif(r ->> 'salary_ok', '')::boolean, nullif(btrim(r ->> 'parent_company'), ''), coalesce((r ->> 'poc_here')::boolean, false))
      on conflict (candidate_id, client_id) do update set
        closer_month = excluded.closer_month, role = excluded.role, salary = excluded.salary, tool_drive = excluded.tool_drive,
        tool_drive_member_id = excluded.tool_drive_member_id, closure_date = excluded.closure_date, round_placed = excluded.round_placed,
        salary_amount = excluded.salary_amount, salary_currency = excluded.salary_currency, salary_unit = excluded.salary_unit,
        salary_ok = excluded.salary_ok, parent_company = excluded.parent_company, poc_here = excluded.poc_here
      returning id into kid;
      if coalesce((r ->> 'poc_here')::boolean, false) then
        update closers set poc_here = false where candidate_id = cid and id <> kid and poc_here;
      end if;
      -- the placing interview is marked Placed (the round placed, else the last live round)
      select x.id into iid from interviews x
       where x.candidate_id = cid and x.client_id = clid
         and x.interview_status not in ('Cancelled', 'Date Pending', 'Rescheduled') and x.round <> 'Loop'
       order by (rp is not null and x.round = rp) desc, x.round_rank desc, x.sort_key desc limit 1;
      if iid is not null then
        update interviews set placement_status = 'Placed' where id = iid and placement_status is distinct from 'Placed';
      end if;
      perform public._co_recalc_placements(cid);
      out := out || jsonb_build_array(jsonb_build_object('key', r -> 'key', 'ok', true, 'id', kid));
    exception when others then
      out := out || jsonb_build_array(jsonb_build_object('key', r -> 'key', 'ok', false, 'error', sqlerrm));
    end;
  end loop;
  insert into activity_log (actor_email, action, entity)
  values (public.co_actor(), format('Coordinator: %s closure(s) saved for %s', (select count(*) from jsonb_array_elements(out) e where (e ->> 'ok')::boolean), to_char(m, 'Mon YYYY')), 'closers');
  return out;
end $$;

create or replace function public.co_delete_closure(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare c closers%rowtype; iid bigint;
begin
  perform public.co_require();
  select * into c from closers where id = p_id;
  if not found then raise exception 'Closure not found'; end if;
  delete from closers where id = p_id;
  delete from incentives where candidate_id = c.candidate_id and client_id = c.client_id
     and incentive_type like 'Final + Placed%' and status = 'Pending' and approval_status <> 'Pending Approval';
  select x.id into iid from interviews x
   where x.candidate_id = c.candidate_id and x.client_id = c.client_id and x.placement_status = 'Placed'
   order by x.round_rank desc, x.sort_key desc limit 1;
  if iid is not null then update interviews set placement_status = null where id = iid; end if;
  perform public._co_recalc_placements(c.candidate_id);
end $$;

-- ---------- Incentives ----------
create or replace function public.co_incentives(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('id', y.id, 'cand', y.candidate_id, 'candName', c.name, 'client', y.client_id, 'clientName', cl.name,
           'label', y.round_label, 'type', y.incentive_type, 'who', y.recipient_name, 'whoId', y.recipient_member_id, 'amount', y.amount,
           'status', y.status, 'approval', y.approval_status, 'date', y.event_date, 'interview', y.interview_id,
           'locked', public.co_month_locked(y.event_date),
           'reassigned', exists (select 1 from audit_log a where a.entity = 'incentives' and a.entity_id = y.id and a.action = 'update' and a.changes ? 'recipient_name'))
           order by y.event_date, y.id)
           from incentives y join candidates c on c.id = y.candidate_id join clients cl on cl.id = y.client_id
          where y.event_date between p_from and p_to), '[]'::jsonb);
end $$;

create or replace function public.co_incentive_log(p_id bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('at', a.at, 'actor', a.actor, 'action', a.action, 'changes', a.changes, 'note', a.note) order by a.at, a.id)
                     from audit_log a where a.entity = 'incentives' and a.entity_id = p_id), '[]'::jsonb);
end $$;

create or replace function public.co_months() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('month', to_char(z.m, 'YYYY-MM'), 'count', z.n, 'total', z.t,
           'locked', coalesce(im.locked, false), 'reason', im.reason, 'by', im.by, 'at', im.at) order by z.m desc)
           from (select date_trunc('month', event_date)::date m, count(*) n, sum(amount) t from incentives
                  where event_date >= (date_trunc('month', public.co_today()) - interval '23 months')::date group by 1) z
           left join incentive_months im on im.month = z.m), '[]'::jsonb);
end $$;

create or replace function public.co_month_lock(p_month date, p_lock boolean, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare m date := date_trunc('month', p_month)::date;
begin
  perform public.co_require();
  if m is null then raise exception 'Choose the month'; end if;
  if not p_lock and coalesce(btrim(p_reason), '') = '' then raise exception 'Give a reason to reopen the month'; end if;
  insert into incentive_months (month, locked, reason, by, at) values (m, p_lock, nullif(btrim(coalesce(p_reason, '')), ''), public.co_actor(), now())
  on conflict (month) do update set locked = excluded.locked, reason = excluded.reason, by = excluded.by, at = excluded.at;
  insert into audit_log (actor, entity, action, changes, note)
  values (public.co_actor(), 'incentive_months', case when p_lock then 'lock' else 'reopen' end, jsonb_build_object('month', to_char(m, 'YYYY-MM')),
          nullif(btrim(coalesce(p_reason, '')), ''));
  insert into activity_log (actor_email, action, entity)
  values (public.co_actor(), format('Coordinator: incentives of %s %s%s', to_char(m, 'Mon YYYY'), case when p_lock then 'closed' else 'reopened' end,
          case when coalesce(btrim(p_reason), '') <> '' then ' (' || btrim(p_reason) || ')' else '' end), 'incentives');
end $$;

create or replace function public.co_month_log() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.co_require();
  return coalesce((select jsonb_agg(jsonb_build_object('at', a.at, 'actor', a.actor, 'action', a.action, 'month', a.changes ->> 'month', 'reason', a.note) order by a.at desc)
                     from audit_log a where a.entity = 'incentive_months'), '[]'::jsonb);
end $$;

do $g$
declare f text;
begin
  foreach f in array array[
    'co_role()', 'co_require()', 'co_me()', 'co_lookups()', 'co_candidates()', 'co_duplicates()',
    'co_check_candidate(text,text,text,text)', 'co_add_candidate(jsonb)', 'co_update_candidate(bigint,jsonb)',
    'co_bulk_candidates(bigint[],jsonb,boolean)', 'co_not_duplicate(bigint,bigint)', 'co_candidate_history(bigint)',
    'co_merge_candidates(bigint,bigint,jsonb,boolean)', 'co_unmerge(bigint)', 'co_recent_merges()',
    'co_missing_rounds(bigint,bigint,text)', 'co_candidate_rounds(bigint,text,text)', 'co_interviews(date,date,text)',
    'co_save_interviews(jsonb)', 'co_update_interview(bigint,jsonb)', 'co_pending_add(jsonb)', 'co_pending_list()',
    'co_pending_dismiss(bigint,text)', 'co_alerts()', 'co_closure_prefill(jsonb)', 'co_closures(date)',
    'co_save_closures(date,jsonb)', 'co_delete_closure(bigint)', 'co_incentives(date,date)', 'co_incentive_log(bigint)',
    'co_months()', 'co_month_lock(date,boolean,text)', 'co_month_log()'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $g$;

-- ---------- 7. Existing data with the new rules (preview unless apply_changes = true) ----------
-- Only candidates placed with more than one client (Technical POC once) and placements followed by a
-- later round (no progression incentive from the placing round). Other candidates are not touched.
create temp table if not exists co_rules_out (change text, candidate text, client text, incentive text, recipient text,
                                              amount numeric, event_date date, before text);
truncate co_rules_out;

do $fix$
declare
  apply_changes constant boolean := false;      -- false = preview only; true = save the changes
  res jsonb;
  r record;
begin
  begin
    create temp table co_snap on commit drop as
      select id, candidate_id, client_id, round_label, incentive_type, recipient_name, amount, event_date from incentives;
    for r in
      select distinct candidate_id from (
        select z.candidate_id from (select k.candidate_id, k.client_id from closers k
                                    union select x.candidate_id, x.client_id from interviews x where x.placement_status = 'Placed') z
         group by z.candidate_id having count(distinct z.client_id) > 1
        union
        select x.candidate_id from interviews x
         where (x.placement_status = 'Placed' or exists (select 1 from closers k where k.candidate_id = x.candidate_id and k.client_id = x.client_id and k.round_placed = x.round))
           and exists (select 1 from interviews y where y.candidate_id = x.candidate_id and y.client_id = x.client_id
                         and y.round_rank > x.round_rank and y.round <> 'Loop' and y.interview_status not in ('Cancelled', 'Date Pending'))) s loop
      perform public._co_recalc_placements(r.candidate_id);
    end loop;

    select coalesce(jsonb_agg(d), '[]'::jsonb) into res from (
      select 'added' as change, n.candidate_id, n.client_id, n.round_label || ' · ' || n.incentive_type as inc, n.recipient_name as who, n.amount, n.event_date, null::text as before
        from incentives n where not exists (select 1 from co_snap s where s.id = n.id)
      union all
      select 'removed', s.candidate_id, s.client_id, s.round_label || ' · ' || s.incentive_type, s.recipient_name, s.amount, s.event_date, null
        from co_snap s where not exists (select 1 from incentives n where n.id = s.id)
      union all
      select 'changed', n.candidate_id, n.client_id, n.round_label || ' · ' || n.incentive_type, n.recipient_name, n.amount, n.event_date,
             concat_ws(' · ', case when s.recipient_name is distinct from n.recipient_name then 'recipient was “' || coalesce(s.recipient_name, '') || '”' end,
                       case when s.event_date is distinct from n.event_date then 'date was ' || s.event_date end,
                       case when s.amount is distinct from n.amount then 'amount was ' || s.amount end)
        from incentives n join co_snap s on s.id = n.id
       where s.recipient_name is distinct from n.recipient_name or s.event_date is distinct from n.event_date or s.amount is distinct from n.amount) d;

    if not apply_changes then
      raise exception using errcode = 'P0001', message = 'preview';     -- undo everything in this block
    end if;
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'preview' then raise; end if;
  end;

  insert into co_rules_out
  select (case when apply_changes then '' else 'WOULD BE ' end) || (e ->> 'change'), cd.name, cl.name, e ->> 'inc', e ->> 'who',
         (e ->> 'amount')::numeric, (e ->> 'event_date')::date, e ->> 'before'
    from jsonb_array_elements(res) e
    left join candidates cd on cd.id = (e ->> 'candidate_id')::bigint
    left join clients cl on cl.id = (e ->> 'client_id')::bigint;
  if not exists (select 1 from co_rules_out) then
    insert into co_rules_out (change) values ('nothing to change');
  end if;
end $fix$;

notify pgrst, 'reload schema';

-- Result: incentives added / removed / changed by the new rules (or that would be, in the preview)
select change, candidate, client, incentive, recipient, amount, event_date, before
  from co_rules_out order by change, candidate, event_date;
