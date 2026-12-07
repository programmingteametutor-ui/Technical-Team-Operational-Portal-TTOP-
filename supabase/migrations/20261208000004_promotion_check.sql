-- =====================================================================
-- TTOP · Promotion check (2026-12-08)
--
-- A promotions list from the old tool (Promotion Date, Handler, Candidate, Client, From Round,
-- To Round, Previous Date, Amount) is pasted on the TTOP page "Promotion check". Each line is
-- checked against TTOP:
--   1. Is the candidate / client in TTOP?                       no  -> "Needs a fix" (correct the name on the page)
--   2. Are the From round and To round interviews there?      no  -> proposal: add the missing interview(s)
--      (a To round that is Date Pending gets the date instead)
--   3. Which earlier round does the incentive rule pay?       another round -> "Nothing to do" (different rule, shown)
--   4. Does that earlier round have the old tool's handler as Tool Drive?  no -> proposal: set the Tool Drive
--   5. Is the round progression incentive there?              no  -> proposal: recalculate it
-- NOTHING is changed until an admin presses Approve on the page. Approving makes the change; the
-- incentive is then made by the normal incentive rules (generate_incentives), and the line is
-- checked again (a second step, if any, waits for approval again).
--
-- Safe to run again. Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

-- client aliases (also added by 20261208000001_merge_clients.sql)
alter table public.clients add column if not exists aliases text[] not null default '{}';

create table if not exists public.promotion_check (
  id           bigint generated always as identity primary key,
  batch        text not null,                 -- the list's name, e.g. "HYD Nov 2026"
  line_no      int not null,
  promo_date   date,                          -- old tool: Promotion Date (the To round's date)
  handler      text not null,                 -- old tool: Handler (Tool Drive of the From round)
  candidate    text not null,
  client       text not null,                 -- client name used for matching (cleaned)
  client_full  text,                          -- client text as it was in the list
  from_round   text not null,                 -- 'Round 1' ... 'Final'
  to_round     text not null,
  prev_date    date,                          -- old tool: Previous Date (the From round's date)
  amount       numeric,
  candidate_id bigint references public.candidates(id) on delete set null,
  client_id    bigint references public.clients(id) on delete set null,
  status       text not null default 'Pending'
               check (status in ('Pending', 'Needs a fix', 'Nothing to do', 'Done', 'Rejected')),
  finding      text,                          -- what the check found
  action       text check (action in ('add_interviews', 'set_tool_drive', 'recalculate')),
  action_detail jsonb,
  proposal     text,                          -- the change Approve will make, in words
  result       text,                          -- what Approve did
  decided_by   text,
  decided_at   timestamptz,
  created_by   text,
  created_at   timestamptz not null default now()
);
create index if not exists promotion_check_batch on public.promotion_check (batch, line_no);
alter table public.promotion_check enable row level security;   -- no policies: only the functions below read or write it
revoke all on public.promotion_check from anon, authenticated;

-- 'Round 3' -> 3, 'Final' -> 99 (same as interviews.round_rank)
create or replace function public.pc_rank(r text) returns int language sql immutable as $$
  select case when r = 'Final' then 99 else nullif(regexp_replace(coalesce(r, ''), '\D', '', 'g'), '')::int end $$;

-- ---------- check one line (sets status / finding / proposal) ----------
create or replace function public.pc_eval(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare
  r promotion_check%rowtype; c_id bigint; cl_id bigint; h_id bigint; h_name text; lbl text;
  f interviews%rowtype; t interviews%rowtype; dp interviews%rowtype; p interviews%rowtype; inc incentives%rowtype;
  adds jsonb := '[]'::jsonb; words text[] := '{}'; today date := (now() at time zone 'Asia/Kolkata')::date;
  fset text := 'Needs a fix';
begin
  select * into r from promotion_check where id = p_id;
  if not found or r.status in ('Done', 'Rejected') then return; end if;
  lbl := r.from_round || ' → ' || r.to_round;
  h_id := public.cp_match_member(r.handler);
  h_name := coalesce((select tm.name from team_members tm where tm.id = h_id), public.tm_canon(r.handler));

  -- 1. candidate and client
  select c.id into c_id from candidates c where public.name_key(c.name) = public.name_key(r.candidate) order by c.id limit 1;
  if c_id is null then
    update promotion_check set candidate_id = null, client_id = null, status = fset, action = null, action_detail = null, proposal = null,
           finding = 'Candidate "' || r.candidate || '" is not in TTOP under this name. Press Fix name and use the name TTOP has.'
     where id = p_id;
    return;
  end if;
  select k.id into cl_id from clients k
   where lower(k.name) = lower(r.client)
      or (public.client_key(k.name) <> '' and public.client_key(k.name) = public.client_key(r.client))
      or exists (select 1 from unnest(k.aliases) a where lower(a) = lower(r.client)
                  or (public.client_key(a) <> '' and public.client_key(a) = public.client_key(r.client)))
   order by exists (select 1 from interviews x where x.client_id = k.id and x.candidate_id = c_id) desc, k.id
   limit 1;
  if cl_id is null then   -- a longer / shorter spelling among this candidate's own clients
    select k.id into cl_id from clients k
     where exists (select 1 from interviews x where x.client_id = k.id and x.candidate_id = c_id)
       and (lower(k.name) like '%' || lower(r.client) || '%' or lower(r.client) like '%' || lower(k.name) || '%')
     order by k.id limit 1;
  end if;
  if cl_id is null then
    update promotion_check set candidate_id = c_id, client_id = null, status = fset, action = null, action_detail = null, proposal = null,
           finding = 'Client "' || r.client || '" is not in TTOP. Press Fix name and use the client name TTOP has.'
     where id = p_id;
    return;
  end if;
  if h_id is null and not public.is_team_name(h_name) then
    update promotion_check set candidate_id = c_id, client_id = cl_id, status = fset, action = null, action_detail = null, proposal = null,
           finding = 'Handler "' || r.handler || '" is not one person on the Tool Drive list, so no incentive can be paid to them. Add them on the Team page (or fix the name), then press Re-check.'
     where id = p_id;
    return;
  end if;

  -- 2. the From and To round interviews (first live call of the round)
  select * into f from interviews x
   where x.candidate_id = c_id and x.client_id = cl_id and x.round = r.from_round
     and x.interview_status not in ('Cancelled', 'Rescheduled', 'Date Pending') and x.interview_date is not null
   order by x.sort_key nulls last, x.id limit 1;
  select * into t from interviews x
   where x.candidate_id = c_id and x.client_id = cl_id and x.round = r.to_round
     and x.interview_status not in ('Cancelled', 'Rescheduled', 'Date Pending') and x.interview_date is not null
   order by x.sort_key nulls last, x.id limit 1;

  if f.id is null then
    adds := adds || jsonb_build_object('round', r.from_round, 'date', coalesce(r.prev_date, r.promo_date), 'toolDrive', h_name);
    words := words || (r.from_round || ' on ' || to_char(coalesce(r.prev_date, r.promo_date), 'DD Mon YYYY') || ' with Tool Drive ' || h_name);
  end if;
  if t.id is null then
    select * into dp from interviews x
     where x.candidate_id = c_id and x.client_id = cl_id and x.round = r.to_round and x.interview_status = 'Date Pending'
     order by x.id limit 1;
    if dp.id is null then
      adds := adds || jsonb_build_object('round', r.to_round, 'date', r.promo_date, 'toolDrive', null);
      words := words || (r.to_round || ' on ' || to_char(r.promo_date, 'DD Mon YYYY'));
    end if;
  end if;
  if jsonb_array_length(adds) > 0 or dp.id is not null then
    update promotion_check set candidate_id = c_id, client_id = cl_id, status = 'Pending', action = 'add_interviews',
           action_detail = jsonb_build_object('add', adds, 'fillDatePending', dp.id, 'fillDate', r.promo_date),
           finding = concat_ws(' ',
             case when f.id is null then 'The ' || r.from_round || ' interview is not in TTOP.' end,
             case when t.id is null and dp.id is null then 'The ' || r.to_round || ' interview is not in TTOP.' end,
             case when dp.id is not null then 'The ' || r.to_round || ' interview is Date Pending (no date), so it pays nothing yet.' end),
           proposal = concat_ws(' ',
             case when jsonb_array_length(adds) > 0 then 'Add interview: ' || array_to_string(words, '; ') || ' (status Completed; you give the call''s time when you approve).' end,
             case when dp.id is not null then 'Give the Date Pending ' || r.to_round || ' interview the date ' || to_char(r.promo_date, 'DD Mon YYYY') || '.' end)
     where id = p_id;
    return;
  end if;

  -- 3. the earlier round the incentive rule pays (generate_incentives: highest round below, latest call)
  select * into p from interviews x
   where x.candidate_id = c_id and x.client_id = cl_id and x.id <> t.id
     and x.interview_status not in ('Cancelled', 'Date Pending') and x.interview_date is not null
     and x.round <> 'Loop' and x.round_rank < t.round_rank
   order by x.round_rank desc, x.sort_key desc nulls last limit 1;
  if p.round is distinct from r.from_round then
    select * into inc from incentives y
     where y.candidate_id = c_id and y.client_id = cl_id and y.incentive_type like 'Round progression%'
       and y.round_label = p.round || ' → ' || r.to_round limit 1;
    update promotion_check set candidate_id = c_id, client_id = cl_id, status = 'Nothing to do', action = null, action_detail = null, proposal = null,
           finding = 'Different rule: the old tool pays "' || lbl || '"; TTOP pays the round just before (' || p.round
                     || ' → ' || r.to_round || ') to that round''s Tool Drive'
                     || coalesce(': ₹' || inc.amount::int || ' to ' || coalesce(nullif(inc.recipient_name, ''), 'nobody') || ' (' || to_char(inc.event_date, 'DD Mon') || ').', ' (' || coalesce(nullif(p.tool_drive, ''), 'no Tool Drive') || ').')
     where id = p_id;
    return;
  end if;

  -- 4. that earlier round's Tool Drive must be the old tool's handler
  if (h_id is not null and p.tool_drive_member_id is distinct from h_id)
     or (h_id is null and lower(coalesce(public.tm_canon(p.tool_drive), '')) <> lower(h_name)) then
    update promotion_check set candidate_id = c_id, client_id = cl_id, status = 'Pending', action = 'set_tool_drive',
           action_detail = jsonb_build_object('interviewId', p.id, 'from', p.tool_drive, 'to', h_name),
           finding = 'The ' || p.round || ' call on ' || to_char(p.interview_date, 'DD Mon YYYY') || ' has Tool Drive "'
                     || coalesce(nullif(p.tool_drive, ''), 'nobody') || '"; the old tool says ' || r.handler || '.',
           proposal = 'Set the Tool Drive of the ' || p.round || ' call on ' || to_char(p.interview_date, 'DD Mon YYYY') || ' to ' || h_name || '.'
     where id = p_id;
    return;
  end if;

  -- 5. the incentive
  select * into inc from incentives y
   where y.candidate_id = c_id and y.client_id = cl_id and y.incentive_type like 'Round progression%' and y.round_label = lbl limit 1;
  if inc.id is null then
    update promotion_check set candidate_id = c_id, client_id = cl_id, status = 'Pending', action = 'recalculate',
           action_detail = jsonb_build_object('interviewId', t.id),
           finding = 'Both interviews and the Tool Drive are right, but the "' || lbl || '" incentive is missing.',
           proposal = 'Recalculate the incentives of this candidate and client.'
     where id = p_id;
    return;
  end if;
  update promotion_check set candidate_id = c_id, client_id = cl_id, status = 'Nothing to do', action = null, action_detail = null, proposal = null,
         finding = 'OK in TTOP: ₹' || inc.amount::int || ' to ' || coalesce(nullif(inc.recipient_name, ''), 'nobody') || ', dated '
                   || to_char(inc.event_date, 'DD Mon YYYY') || ' (' || inc.status || case when inc.approval_status = 'Pending Approval' then ', edit waiting for approval' else '' end || ')'
                   || case when date_trunc('month', inc.event_date) <> date_trunc('month', coalesce(r.promo_date, inc.event_date))
                           then '. Note: a different month from the old tool (' || to_char(r.promo_date, 'Mon YYYY') || ') because the ' || r.to_round || ' call is dated ' || to_char(t.interview_date, 'DD Mon YYYY') || '.' else '' end
                   || case when inc.amount is distinct from r.amount then '. Note: the old tool says ₹' || r.amount::int || '.' else '' end
   where id = p_id;
end $$;

-- ---------- load a pasted list ----------
create or replace function public.pc_load(p_batch text, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare x jsonb; n int := 0; d int := 0; new_id bigint; prev bigint; b text := btrim(coalesce(p_batch, ''));
begin
  if not public.is_admin() then raise exception 'Only an admin can check promotions' using errcode = '42501'; end if;
  if b = '' then raise exception 'Give the list a name'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'No lines to check'; end if;
  for x in select * from jsonb_array_elements(p_rows) loop
    n := n + 1; prev := null;
    select id into prev from promotion_check
     where batch = b and public.name_key(candidate) = public.name_key(x->>'candidate') and lower(client) = lower(x->>'client')
       and from_round = x->>'fromRound' and to_round = x->>'toRound' and lower(handler) = lower(x->>'handler')
     order by id limit 1;
    insert into promotion_check (batch, line_no, promo_date, handler, candidate, client, client_full, from_round, to_round, prev_date, amount, created_by)
    values (b, coalesce((x->>'n')::int, n), nullif(x->>'promoDate', '')::date, btrim(x->>'handler'), btrim(x->>'candidate'),
            btrim(x->>'client'), x->>'clientFull', x->>'fromRound', x->>'toRound', nullif(x->>'prevDate', '')::date,
            nullif(x->>'amount', '')::numeric, coalesce(auth.jwt() ->> 'email', ''))
    returning id into new_id;
    if prev is not null then
      d := d + 1;
      update promotion_check set status = 'Nothing to do',
             finding = 'Listed twice in the old tool: the same promotion is line ' || (select line_no from promotion_check where id = prev) || '. TTOP pays it once.'
       where id = new_id;
    else
      perform public.pc_eval(new_id);
    end if;
  end loop;
  insert into activity_log (actor_email, action, entity)
  values (coalesce(auth.jwt() ->> 'email', ''), format('Promotion check: list "%s" loaded, %s lines', b, n), 'promotion_check');
  return jsonb_build_object('batch', b, 'lines', n, 'duplicates', d,
    'byStatus', (select jsonb_object_agg(status, c) from (select status, count(*) c from promotion_check where batch = b group by status) s));
end $$;

-- ---------- approve / reject one line ----------
-- p_time: the time of an interview that Approve adds (or of a Date Pending one it fills in). A Scheduled or
-- Completed interview must have a date AND a time (constraint interviews_date_required); the old list has
-- no time, so the page asks for it (12:00 PM when left as it is).
drop function if exists public.pc_decide(bigint, boolean);   -- first version had no p_time
create or replace function public.pc_decide(p_id bigint, p_approve boolean, p_time time default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  r promotion_check%rowtype; a jsonb; who text := coalesce(auth.jwt() ->> 'email', ''); today date := (now() at time zone 'Asia/Kolkata')::date;
  done_txt text; new_id bigint; ivid bigint; inc incentives%rowtype;
  v_time time := coalesce(p_time, time '12:00');
  t_note text := case when p_time is null then ' Time not in the old list: 12:00 PM used.' else '' end;
begin
  if not public.is_admin() then raise exception 'Only an admin can approve promotion fixes' using errcode = '42501'; end if;
  select * into r from promotion_check where id = p_id for update;
  if not found then raise exception 'Line not found'; end if;
  if r.status <> 'Pending' then raise exception 'This line is not waiting for approval (it is %)', r.status; end if;
  if not p_approve then
    update promotion_check set status = 'Rejected', decided_by = who, decided_at = now(), result = 'Rejected: nothing changed' where id = p_id;
    return (select to_jsonb(z) from promotion_check z where id = p_id);
  end if;

  -- check again right now: the data may have changed since the list was loaded
  perform public.pc_eval(p_id);
  select * into r from promotion_check where id = p_id;
  if r.status <> 'Pending' then
    update promotion_check set result = 'Nothing changed: ' || coalesce(r.finding, ''), decided_by = who, decided_at = now(),
           status = case when r.status = 'Nothing to do' then 'Done' else r.status end where id = p_id;
    return (select to_jsonb(z) from promotion_check z where id = p_id);
  end if;

  if r.action = 'add_interviews' then
    for a in select * from jsonb_array_elements(coalesce(r.action_detail->'add', '[]'::jsonb)) loop
      -- never twice: the same round on the same date
      if not exists (select 1 from interviews x where x.candidate_id = r.candidate_id and x.client_id = r.client_id
                       and x.round = a->>'round' and x.interview_date = (a->>'date')::date and x.interview_status <> 'Cancelled') then
        insert into interviews (candidate_id, client_id, interview_date, interview_time, round, source, tool_drive, interview_status, notes)
        values (r.candidate_id, r.client_id, (a->>'date')::date, v_time, a->>'round', 'Direct', nullif(a->>'toolDrive', ''),
                case when (a->>'date')::date <= today then 'Completed' else 'Scheduled' end,
                'Added by Promotion check (old tool list "' || r.batch || '", line ' || r.line_no || ').' || t_note)
        returning id into new_id;
      end if;
    end loop;
    if (r.action_detail->>'fillDatePending') is not null then
      update interviews set interview_date = (r.action_detail->>'fillDate')::date, interview_time = coalesce(interview_time, v_time),
             interview_status = case when (r.action_detail->>'fillDate')::date <= today then 'Completed' else 'Scheduled' end
       where id = (r.action_detail->>'fillDatePending')::bigint and interview_status = 'Date Pending';
    end if;
    done_txt := coalesce(r.proposal, 'Interview added');
  elsif r.action = 'set_tool_drive' then
    update interviews set tool_drive = r.action_detail->>'to' where id = (r.action_detail->>'interviewId')::bigint;
    done_txt := coalesce(r.proposal, 'Tool Drive set');
  elsif r.action = 'recalculate' then
    ivid := (r.action_detail->>'interviewId')::bigint;
    perform public.generate_incentives(ivid);
    done_txt := 'Incentives recalculated';
  end if;

  -- what is there now
  perform public.pc_eval(p_id);
  select * into r from promotion_check where id = p_id;
  if r.status = 'Pending' then
    -- one more step is needed (for example the Tool Drive after adding an interview): it waits for approval again
    update promotion_check set result = 'Done: ' || done_txt || ' Next step below waits for approval.', decided_by = who, decided_at = now() where id = p_id;
  else
    update promotion_check set status = 'Done', decided_by = who, decided_at = now(),
           result = 'Done: ' || done_txt || ' Now: ' || coalesce(r.finding, '') where id = p_id;
  end if;
  insert into activity_log (actor_email, action, entity)
  values (who, format('Promotion check approved: %s · %s · %s → %s (%s)', r.candidate, r.client, r.from_round, r.to_round, done_txt), 'promotion_check');
  return (select to_jsonb(z) from promotion_check z where id = p_id);
end $$;

-- ---------- correct the candidate / client name of a line, then check it again ----------
create or replace function public.pc_edit(p_id bigint, p_candidate text, p_client text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only an admin can edit promotion lines' using errcode = '42501'; end if;
  update promotion_check set candidate = coalesce(nullif(btrim(p_candidate), ''), candidate),
         client = coalesce(nullif(btrim(p_client), ''), client), status = 'Pending'
   where id = p_id and status in ('Pending', 'Needs a fix', 'Nothing to do');
  if not found then raise exception 'This line can no longer be changed'; end if;
  perform public.pc_eval(p_id);
  return (select to_jsonb(z) from promotion_check z where id = p_id);
end $$;

-- ---------- check every open line of a list again ----------
create or replace function public.pc_recheck(p_batch text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare x record;
begin
  if not public.is_admin() then raise exception 'Only an admin can check promotions' using errcode = '42501'; end if;
  for x in select id from promotion_check where batch = p_batch and status in ('Pending', 'Needs a fix', 'Nothing to do')
             and coalesce(finding, '') not like 'Listed twice%' loop
    perform public.pc_eval(x.id);
  end loop;
  return (select jsonb_object_agg(status, c) from (select status, count(*) c from promotion_check where batch = p_batch group by status) s);
end $$;

-- ---------- read ----------
create or replace function public.pc_batches() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only an admin can check promotions' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(b order by b->>'created' desc), '[]'::jsonb) from (
    select jsonb_build_object('batch', batch, 'created', max(created_at), 'lines', count(*),
             'pending', count(*) filter (where status = 'Pending'), 'fix', count(*) filter (where status = 'Needs a fix'),
             'done', count(*) filter (where status = 'Done')) b
      from promotion_check group by batch) z);
end $$;

create or replace function public.pc_list(p_batch text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only an admin can check promotions' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object(
            'id', z.id, 'n', z.line_no, 'promoDate', z.promo_date, 'handler', z.handler, 'candidate', z.candidate, 'client', z.client,
            'clientFull', z.client_full, 'fromRound', z.from_round, 'toRound', z.to_round, 'prevDate', z.prev_date, 'amount', z.amount,
            'status', z.status, 'finding', z.finding, 'action', z.action, 'proposal', z.proposal, 'result', z.result,
            'decidedBy', z.decided_by, 'decidedAt', z.decided_at) order by z.line_no, z.id), '[]'::jsonb)
            from promotion_check z where z.batch = p_batch);
end $$;

create or replace function public.pc_delete_batch(p_batch text) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.is_admin() then raise exception 'Only an admin can delete a promotion list' using errcode = '42501'; end if;
  delete from promotion_check where batch = p_batch; get diagnostics n = row_count;
  return n;   -- only the check list goes; interviews and incentives already changed stay
end $$;

do $g$
begin
  revoke all on function public.pc_eval(bigint) from public, anon, authenticated;
  revoke all on function public.pc_load(text, jsonb), public.pc_decide(bigint, boolean, time), public.pc_edit(bigint, text, text),
                public.pc_recheck(text), public.pc_batches(), public.pc_list(text), public.pc_delete_batch(text) from public, anon;
  grant execute on function public.pc_load(text, jsonb), public.pc_decide(bigint, boolean, time), public.pc_edit(bigint, text, text),
                public.pc_recheck(text), public.pc_batches(), public.pc_list(text), public.pc_delete_batch(text) to authenticated;
end $g$;

notify pgrst, 'reload schema';
