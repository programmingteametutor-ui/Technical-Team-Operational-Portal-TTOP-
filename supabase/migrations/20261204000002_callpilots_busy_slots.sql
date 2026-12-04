-- =====================================================================
-- Call Pilots: Busy slots (2026-12-04)
--
-- Like the Call Tracker's BusySlots sheet: a person is busy from a time for some minutes
-- (a meeting, a class, a break). Auto assign on Assign Interviews never gives them a call
-- that overlaps it.
--   * day empty  -> every day (like the sheet)
--   * day set    -> only that day
-- Times before 6:00 AM belong to the night after the day's list, as everywhere else.
-- Admins manage the slots of their own team's people. Run after 20261204000001. Safe to run again.
-- Supabase > SQL Editor > New query > paste this whole file > Run.
-- =====================================================================

create table if not exists public.cp_busy_slots (
  id bigint generated always as identity primary key,
  member_id bigint not null references public.team_members(id) on delete cascade,
  start_time time not null,
  duration_minutes int not null check (duration_minutes between 5 and 1440),
  day date,                                   -- null = every day
  note text,
  created_by text,
  created_at timestamptz not null default now()
);
create index if not exists cp_busy_slots_member on public.cp_busy_slots (member_id);
alter table public.cp_busy_slots enable row level security;
revoke all on public.cp_busy_slots from anon, authenticated;   -- only through the functions below

-- Slots that apply on a date (every-day ones and that day's), for people the admin can assign
create or replace function public.cp_busy_slots(p_date date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.cp_require(true);
  return (select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'memberId', b.member_id, 'name', tm.name,
            'time', to_char(b.start_time, 'HH24:MI'), 'duration', b.duration_minutes, 'day', b.day, 'note', b.note)
            order by extract(epoch from b.start_time) + case when b.start_time < time '06:00' then 86400 else 0 end, tm.name), '[]'::jsonb)
            from cp_busy_slots b join team_members tm on tm.id = b.member_id
           where (b.day is null or b.day = p_date) and public.cp_member_assignable(b.member_id));
end $$;

create or replace function public.cp_add_busy_slot(p_member bigint, p_time time, p_duration int, p_day date default null, p_note text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare nid bigint;
begin
  perform public.cp_require(true);
  if not public.cp_member_assignable(p_member) then raise exception 'This person is not in your team' using errcode = '42501'; end if;
  if p_time is null then raise exception 'Choose the start time'; end if;
  if coalesce(p_duration, 0) < 5 or p_duration > 1440 then raise exception 'Duration must be between 5 and 1440 minutes'; end if;
  insert into cp_busy_slots (member_id, start_time, duration_minutes, day, note, created_by)
  values (p_member, p_time, p_duration, p_day, public.cp_clean(p_note), public.cp_email()) returning id into nid;
  insert into activity_log (actor_email, action, entity, entity_id)
  values (public.cp_email(), format('Call Pilots busy slot added: member %s, %s for %s min, %s', p_member, p_time, p_duration, coalesce(p_day::text, 'every day')), 'cp_busy_slots', nid::text);
  return nid;
end $$;

create or replace function public.cp_delete_busy_slot(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare m bigint;
begin
  perform public.cp_require(true);
  select member_id into m from cp_busy_slots where id = p_id;
  if m is null then return; end if;
  if not public.cp_member_assignable(m) then raise exception 'This person is not in your team' using errcode = '42501'; end if;
  delete from cp_busy_slots where id = p_id;
  insert into activity_log (actor_email, action, entity, entity_id)
  values (public.cp_email(), 'Call Pilots busy slot removed', 'cp_busy_slots', p_id::text);
end $$;

do $g$
begin
  revoke all on function public.cp_busy_slots(date), public.cp_add_busy_slot(bigint, time, int, date, text),
    public.cp_delete_busy_slot(bigint) from public, anon;
  grant execute on function public.cp_busy_slots(date), public.cp_add_busy_slot(bigint, time, int, date, text),
    public.cp_delete_busy_slot(bigint) to authenticated;
end $g$;

-- let the API see the new functions straight away
notify pgrst, 'reload schema';
