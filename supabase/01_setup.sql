-- ═══════════════════════════════════════════════════════════════════════════
-- BYD México · Talent Pool ATS · configuración completa de Supabase
-- Correr UNA vez en el proyecto de Supabase de BYD (NUNCA en el de Simply Capital).
-- Pega todo en SQL Editor > New query > Run. Se puede correr más de una vez.
-- Al final debe mostrar 14 tablas, todas con rls = true.
-- Después da de alta al equipo con 02_equipo.sql.
-- ═══════════════════════════════════════════════════════════════════════════

-- ┌─────────────────────────────────────────────── from schema.sql
-- BYD ATS: database schema for a NEW, empty Supabase project.
-- Draft for review. Not run anywhere yet. Contains no Changan data.
-- Run once in the Supabase SQL editor (or as the first migration) after approval.

create extension if not exists pgcrypto;

-- Recruiters who can sign in to the ATS (linked to Supabase Auth users)
create table if not exists public.team_members (
  user_id     uuid primary key references auth.users(id) on delete cascade,
  full_name   text not null,
  role        text not null default 'recruiter' check (role in ('admin','recruiter','hiring_manager')),
  created_at  timestamptz not null default now()
);

create table if not exists public.vacancies (
  id            uuid primary key default gen_random_uuid(),
  title         text not null,
  department    text not null default 'ventas',
  location      text default 'Ciudad de México',
  headcount     int  not null default 1,
  status        text not null default 'Open',
  approved      boolean not null default false,
  supervisor    text,
  responsible   text,
  salary_offer  text,
  notes         text,
  is_public     boolean not null default false,   -- shown on the public apply portal
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create table if not exists public.candidates (
  id            uuid primary key default gen_random_uuid(),
  name          text not null,
  email         text,
  phone         text,
  position      text,
  department    text default 'ventas',
  vacancy_id    uuid references public.vacancies(id) on delete set null,
  source        text,                 -- Indeed, LinkedIn, Portal, Referral...
  stage         text not null default 'new',
  rating        int default 0,
  tags          text[] default '{}',
  salary        text,
  resume_path   text,                 -- path in the private "resumes" bucket
  onsite_ok     boolean,
  data          jsonb default '{}',   -- extra portal answers and AI score
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index if not exists candidates_vacancy_idx on public.candidates (vacancy_id);
create index if not exists candidates_email_idx on public.candidates (lower(email));

-- Calls, SMS, emails and notes on a candidate's timeline
create table if not exists public.interactions (
  id            uuid primary key default gen_random_uuid(),
  candidate_id  uuid not null references public.candidates(id) on delete cascade,
  type          text not null,        -- Call, SMS (Google Voice), Email, Note...
  notes         text,
  author        text,
  created_at    timestamptz not null default now()
);
create index if not exists interactions_candidate_idx on public.interactions (candidate_id);

-- Applications from the public portal. Anyone can submit; only the team can read.
create table if not exists public.applications (
  id            uuid primary key default gen_random_uuid(),
  vacancy_id    uuid references public.vacancies(id) on delete set null,
  name          text not null,
  email         text,
  phone         text,
  answers       jsonb not null default '{}',
  resume_path   text,
  booked_call   timestamptz,
  candidate_id  uuid references public.candidates(id) on delete set null,  -- set when imported
  created_at    timestamptz not null default now()
);

create table if not exists public.events (
  id            uuid primary key default gen_random_uuid(),
  candidate_id  uuid references public.candidates(id) on delete cascade,
  title         text not null,
  starts_at     timestamptz not null,
  duration_min  int default 15,
  status        text default 'scheduled',
  notes         text,
  created_at    timestamptz not null default now()
);

create table if not exists public.audit_log (
  id          bigint generated always as identity primary key,
  actor       uuid default auth.uid(),
  action      text not null,
  entity      text,
  entity_id   text,
  created_at  timestamptz not null default now()
);

-- ── Row level security ──────────────────────────────────────────────
create or replace function public.is_team() returns boolean
language sql stable security definer set search_path = public as
$$ select exists (select 1 from public.team_members where user_id = auth.uid()) $$;

alter table public.team_members enable row level security;
alter table public.vacancies    enable row level security;
alter table public.candidates   enable row level security;
alter table public.interactions enable row level security;
alter table public.applications enable row level security;
alter table public.events       enable row level security;
alter table public.audit_log    enable row level security;

drop policy if exists team_read_members on public.team_members;
create policy team_read_members on public.team_members for select using (public.is_team());

drop policy if exists team_all on public.vacancies;
create policy team_all on public.vacancies    for all using (public.is_team()) with check (public.is_team());
drop policy if exists team_all on public.candidates;
create policy team_all on public.candidates   for all using (public.is_team()) with check (public.is_team());
drop policy if exists team_all on public.interactions;
create policy team_all on public.interactions for all using (public.is_team()) with check (public.is_team());
drop policy if exists team_all on public.applications;
create policy team_all on public.applications for all using (public.is_team()) with check (public.is_team());
drop policy if exists team_all on public.events;
create policy team_all on public.events       for all using (public.is_team()) with check (public.is_team());
drop policy if exists team_read on public.audit_log;
create policy team_read on public.audit_log   for select using (public.is_team());
drop policy if exists team_write on public.audit_log;
create policy team_write on public.audit_log  for insert with check (public.is_team());

-- Public portal: anyone may see open public vacancies and submit an application, nothing else
drop policy if exists public_open_vacancies on public.vacancies;
create policy public_open_vacancies on public.vacancies for select to anon
  using (is_public and status = 'Open');
drop policy if exists public_apply on public.applications;
create policy public_apply on public.applications for insert to anon
  with check (candidate_id is null);

-- ── Private storage for resumes ─────────────────────────────────────
insert into storage.buckets (id, name, public, file_size_limit)
values ('resumes', 'resumes', false, 20971520)
on conflict (id) do nothing;

drop policy if exists team_resumes on storage.objects;
create policy team_resumes on storage.objects for all
  using (bucket_id = 'resumes' and public.is_team())
  with check (bucket_id = 'resumes' and public.is_team());
drop policy if exists public_upload_resume on storage.objects;
create policy public_upload_resume on storage.objects for insert to anon
  with check (bucket_id = 'resumes' and (storage.foldername(name))[1] = 'applications');

-- ┌─────────────────────────────────────────────── from 02_shared_data.sql
-- BYD ATS: shared data between computers.
-- Run in the "BYD" Supabase project AFTER schema.sql. Safe to run more than once.

-- 1. One shared copy of the ATS data, readable and writable only by team members
create table if not exists public.ats_state (
  id          text primary key,
  data        jsonb not null default '{}',
  updated_at  timestamptz not null default now(),
  updated_by  text
);
alter table public.ats_state enable row level security;
drop policy if exists team_all on public.ats_state;
create policy team_all on public.ats_state for all
  using (public.is_team()) with check (public.is_team());

-- 2. El equipo se da de alta aparte, con 02_equipo.sql

-- ┌─────────────────────────────────────────────── from 06_daily_history.sql
-- 06_daily_history.sql
-- Saves a copy of the ATS every day in Supabase (one row per day), so you keep a daily
-- history of the pipeline and the Dashboard can show how it moved during the week.
-- Run once in Supabase > SQL Editor. Safe to run more than once.
-- It only ADDS a new table, a function and a nightly job. It does not change public.ats_state.

-- 1. One row per day: how many candidates were in each stage + a full copy of the data
create table if not exists public.ats_daily_history (
  day          date primary key,
  stage_counts jsonb not null default '{}',
  total        int   not null default 0,
  data         jsonb,
  saved_at     timestamptz not null default now(),
  saved_by     text
);
alter table public.ats_daily_history enable row level security;
drop policy if exists team_read on public.ats_daily_history;
create policy team_read on public.ats_daily_history for select using (public.is_team());

-- 2. Takes today's snapshot (Mexico City date). Called by the nightly job and by the ATS itself.
create or replace function public.ats_snapshot_today(p_by text default 'auto')
returns date
language plpgsql
security definer
set search_path = public
as $$
declare
  d  date := (now() at time zone 'America/Mexico_City')::date;
  st jsonb;
begin
  if auth.uid() is not null and not public.is_team() then
    raise exception 'not allowed';
  end if;
  select data into st from public.ats_state where id = 'main';
  if st is null then return null; end if;

  insert into public.ats_daily_history (day, stage_counts, total, data, saved_at, saved_by)
  select d,
         coalesce((select jsonb_object_agg(stage, n)
                     from (select coalesce(c->>'stage', 'new') as stage, count(*) as n
                             from jsonb_array_elements(coalesce(st->'candidates', '[]'::jsonb)) c
                            group by 1) x), '{}'::jsonb),
         jsonb_array_length(coalesce(st->'candidates', '[]'::jsonb)),
         st, now(), p_by
  on conflict (day) do update
     set stage_counts = excluded.stage_counts,
         total        = excluded.total,
         data         = excluded.data,
         saved_at     = excluded.saved_at,
         saved_by     = excluded.saved_by;

  -- Keep the full copy for 90 days; the daily counts stay forever
  update public.ats_daily_history set data = null where day < d - 90 and data is not null;
  return d;
end;
$$;
revoke all on function public.ats_snapshot_today(text) from public, anon;
grant execute on function public.ats_snapshot_today(text) to authenticated;

-- 3. Nightly job at 05:55 UTC (11:55 PM in Mexico City, all year)
create extension if not exists pg_cron;
select cron.unschedule(jobid) from cron.job where jobname = 'ats-daily-snapshot';
select cron.schedule('ats-daily-snapshot', '55 5 * * *', $$select public.ats_snapshot_today('nightly')$$);

-- 4. First snapshot now, then check: you should see today's date and your candidate count
select public.ats_snapshot_today('first run');
select day, total, stage_counts, saved_at from public.ats_daily_history order by day desc;

-- ┌─────────────────────────────────────────────── from 10_job_ads_publish.sql
-- BYD ATS · one-time update for the PUBLISH button and careers page (2026-11-03)
-- Run once in the Supabase SQL editor. Safe to run more than once. It only ADDS two columns;
-- no existing data is changed or deleted.
--   ats_id : the requisition id inside the ATS (for example v1), so Publish can update the same job
--   ad     : the published ad text (title, pay, duties, requirements, benefits)
-- Access stays as before: the public can read only jobs with is_public = true and status = 'Open'
-- (policy public_open_vacancies from schema.sql); only team members can publish or change them.

alter table public.vacancies add column if not exists ats_id text;
alter table public.vacancies add column if not exists ad jsonb;
create unique index if not exists vacancies_ats_id_key on public.vacancies (ats_id);

-- Check: should show the two new columns
select column_name, data_type from information_schema.columns
where table_schema = 'public' and table_name = 'vacancies' and column_name in ('ats_id', 'ad');

-- ┌─────────────────────────────────────────────── from 15_stage_history_and_safe_moves.sql
-- 15_stage_history_and_safe_moves.sql   (BYD ATS, 2026-11-18)
-- What it does, in plain words:
--   0. Makes a full backup copy of your ATS data first (ats_state_backup_20261118).
--   1. Adds a revision number to the ATS record (goes up by 1 on every save).
--   2. Adds a stage history table (ats_stage_events): every stage change, by whom, when.
--      It is written by the database itself in the same save, so the times are real.
--   3. Adds a safe "move one candidate" function the ATS uses: it refuses the move if
--      someone else changed that candidate's stage first, instead of silently overwriting.
-- It does NOT change or delete any candidate. Safe to run more than once.
-- Run the whole file in Supabase > SQL Editor. An UNDO block is at the bottom (commented out).

-- ── 0. Backup first ──────────────────────────────────────────────────────────
create table if not exists public.ats_state_backup_20261118 as
  select * from public.ats_state;
alter table public.ats_state_backup_20261118 enable row level security;   -- nobody can read it through the app

-- ── 1. Revision number ──────────────────────────────────────────────────────
alter table public.ats_state add column if not exists rev bigint not null default 0;

-- ── 2. Stage history ────────────────────────────────────────────────────────
create table if not exists public.ats_stage_events (
  id           bigint generated always as identity primary key,
  candidate_id text not null,
  from_stage   text,                      -- null = candidate added
  to_stage     text,                      -- null = candidate removed from the ATS
  changed_at   timestamptz not null default now(),
  actor        uuid,
  actor_email  text,
  source       text not null default 'sync',   -- 'app' (stage button / drag), 'sync' (any other save)
  ok           boolean not null default true,  -- false = move refused (conflict), nothing changed
  note         text
);
create index if not exists ats_stage_events_cand_idx on public.ats_stage_events (candidate_id, changed_at desc);
create index if not exists ats_stage_events_time_idx on public.ats_stage_events (changed_at desc);
alter table public.ats_stage_events enable row level security;
drop policy if exists team_read on public.ats_stage_events;
create policy team_read on public.ats_stage_events for select using (public.is_team());
-- No insert/update/delete policies: only the database functions below can write history.

-- Every save of the ATS record: raise the revision and log each stage that changed
create or replace function public.ats_state_track()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_src   text := coalesce(nullif(current_setting('ats.source', true), ''), 'sync');
  v_email text := coalesce(nullif((auth.jwt() ->> 'email'), ''), new.updated_by);
begin
  new.rev := coalesce(old.rev, 0) + 1;
  if new.id <> 'main' then return new; end if;

  insert into public.ats_stage_events (candidate_id, from_stage, to_stage, actor, actor_email, source, note)
  select coalesce(n.id, o.id), o.stage, n.stage, auth.uid(), v_email,
         case when n.id is null then 'removed' else v_src end,
         case when n.id is null then 'candidate removed from the ATS'
              when o.id is null then 'candidate added' end
  from (select c->>'id' as id, coalesce(c->>'stage', 'new') as stage
          from jsonb_array_elements(coalesce(new.data->'candidates', '[]'::jsonb)) c) n
  full join
       (select c->>'id' as id, coalesce(c->>'stage', 'new') as stage
          from jsonb_array_elements(coalesce(old.data->'candidates', '[]'::jsonb)) c) o
    on o.id = n.id
  where coalesce(n.id, o.id) is not null
    and (n.id is null or o.id is null or o.stage is distinct from n.stage);
  return new;
end;
$$;
drop trigger if exists ats_state_track on public.ats_state;
create trigger ats_state_track before update on public.ats_state
  for each row execute function public.ats_state_track();

-- ── 3. Safe move of one candidate ───────────────────────────────────────────
-- p_expected = the stage the person saw on screen. If the database has another stage,
-- the move is refused and the current stage is returned (conflict).
create or replace function public.ats_move_stage(p_candidate text, p_expected text, p_new text, p_source text default 'app')
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_data  jsonb;
  v_idx   int;
  v_cur   text;
  v_rev   bigint;
  v_at    timestamptz;
  v_email text := coalesce(auth.jwt() ->> 'email', '');
begin
  if not public.is_team() then raise exception 'not allowed'; end if;
  if p_new is null or p_new !~ '^[a-z_]{2,40}$' then raise exception 'invalid stage %', p_new; end if;

  select data into v_data from public.ats_state where id = 'main' for update;   -- one move at a time
  if v_data is null then return jsonb_build_object('ok', false, 'error', 'no_data'); end if;

  select (t.ord - 1)::int, coalesce(t.c->>'stage', 'new') into v_idx, v_cur
    from jsonb_array_elements(coalesce(v_data->'candidates', '[]'::jsonb)) with ordinality as t(c, ord)
   where t.c->>'id' = p_candidate
   limit 1;
  if v_idx is null then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  if v_cur = p_new then
    return jsonb_build_object('ok', true, 'unchanged', true, 'stage', v_cur);
  end if;
  if p_expected is not null and v_cur is distinct from p_expected then
    insert into public.ats_stage_events (candidate_id, from_stage, to_stage, actor, actor_email, source, ok, note)
    values (p_candidate, p_expected, p_new, auth.uid(), v_email, coalesce(p_source, 'app'), false,
            'refused: stage was already ' || v_cur);
    return jsonb_build_object('ok', false, 'conflict', true, 'current', v_cur);
  end if;

  perform set_config('ats.source', coalesce(p_source, 'app'), true);
  update public.ats_state
     set data = jsonb_set(data, array['candidates', v_idx::text, 'stage'], to_jsonb(p_new)),
         updated_at = now(),
         updated_by = v_email
   where id = 'main'
  returning rev, updated_at into v_rev, v_at;
  perform set_config('ats.source', '', true);
  return jsonb_build_object('ok', true, 'stage', p_new, 'from', v_cur, 'rev', v_rev, 'updated_at', v_at);
end;
$$;
revoke all on function public.ats_move_stage(text, text, text, text) from public, anon;
grant execute on function public.ats_move_stage(text, text, text, text) to authenticated;

-- ── Check: backup row count matches, revision column and history table exist ──
select (select count(*) from public.ats_state)                as rows_live,
       (select count(*) from public.ats_state_backup_20261118) as rows_backup,
       (select rev from public.ats_state where id = 'main')    as current_rev,
       (select count(*) from public.ats_stage_events)          as history_rows;

-- ── UNDO (only if ever needed; removes the new parts, keeps your data and the backup) ──
-- drop trigger if exists ats_state_track on public.ats_state;
-- drop function if exists public.ats_state_track();
-- drop function if exists public.ats_move_stage(text, text, text, text);
-- drop table if exists public.ats_stage_events;          -- deletes the stage history log only
-- alter table public.ats_state drop column if exists rev;
-- RESTORE the whole ATS from the backup (ask first; overwrites today's data):
-- update public.ats_state s set data = b.data, updated_at = now() from public.ats_state_backup_20261118 b where s.id = b.id;

-- ┌─────────────────────────────────────────────── from 16_keep_stages_notes_and_dates.sql
-- 16_keep_stages_notes_and_dates.sql   (BYD ATS, 2026-11-25)
-- What it does, in plain words:
--   0. Makes a full backup copy of your ATS data first (ats_state_backup_20261125).
--   1. Stage guard: an old or out-of-date copy of the ATS (a second tab, another computer
--      that was asleep, an old downloaded file) can no longer move a candidate back.
--      A stage only changes when the change is newer than the one already saved.
--      Nobody is sent back to "Sourced" by a sync; only a stage button / drag can do that.
--   2. Notes guard: a save that is missing notes cannot delete them. Missing notes are put
--      back automatically, and every note is also kept in its own table (ats_notes).
--   3. Dates: every candidate gets "addedAt" (date added) and "stageAt" (date they entered
--      their current stage), set by the database clock. Days in pipeline are live.
--   4. Deleted candidates are kept in ats_deleted_candidates, so a delete can be undone.
--   5. Fills ats_notes from your current data, the Nov 18 backup and the daily history,
--      then puts back any note that was lost (it shows you the list first).
-- It does NOT delete or move any candidate. Safe to run more than once.
-- Needs 15_stage_history_and_safe_moves.sql (already run on Nov 18).
-- Run the whole file in Supabase > SQL Editor. An UNDO block is at the bottom.

-- ── 0. Backup first ──────────────────────────────────────────────────────────
create table if not exists public.ats_state_backup_20261125 as
  select * from public.ats_state;
alter table public.ats_state_backup_20261125 enable row level security;

-- ── 1. Notes ledger: one row per note, never deleted ────────────────────────
create table if not exists public.ats_notes (
  candidate_id   text not null,
  note_key       text not null,             -- the note's id (or a fingerprint for very old notes)
  candidate_name text,
  note_type      text,
  note_date      text,
  author         text,
  notes          text,
  note           jsonb not null,            -- the full note exactly as the ATS saved it
  first_seen     timestamptz not null default now(),
  source         text not null default 'save',
  primary key (candidate_id, note_key)
);
create index if not exists ats_notes_seen_idx on public.ats_notes (first_seen desc);
alter table public.ats_notes enable row level security;
drop policy if exists team_read on public.ats_notes;
create policy team_read on public.ats_notes for select using (public.is_team());

-- Deleted candidates (full copy) so a delete can be undone
create table if not exists public.ats_deleted_candidates (
  id           bigint generated always as identity primary key,
  candidate_id text not null,
  name         text,
  data         jsonb not null,
  deleted_at   timestamptz not null default now(),
  actor_email  text
);
alter table public.ats_deleted_candidates enable row level security;
drop policy if exists team_read on public.ats_deleted_candidates;
create policy team_read on public.ats_deleted_candidates for select using (public.is_team());

-- Same key the ATS uses for a note: its id, or date|type|text for notes saved without one
create or replace function public.ats_note_key(p jsonb)
returns text language sql immutable as $$
  select coalesce(nullif(p->>'id', ''),
                  'h:' || md5(coalesce(p->>'date', '') || '|' || coalesce(p->>'type', '') || '|' || coalesce(p->>'notes', '')))
$$;

-- Best time for a value like "2026-11-20" or "2026-11-20T15:04:05Z" (null if not a date)
create or replace function public.ats_ts(p text)
returns timestamptz language plpgsql immutable as $$
begin
  if p is null or p !~ '^\d{4}-\d{2}-\d{2}' then return null; end if;
  if length(p) = 10 then return (p || ' 12:00')::timestamp at time zone 'America/Mexico_City'; end if;
  return p::timestamptz;
exception when others then return null;
end $$;

-- Time this copy says the candidate entered its stage
create or replace function public.ats_stage_time(c jsonb)
returns timestamptz language sql immutable as $$
  select greatest(
    public.ats_ts(c->>'stageAt'),
    (select max(public.ats_ts(h->>'at'))
       from jsonb_array_elements(case when jsonb_typeof(c->'stageHistory') = 'array' then c->'stageHistory' else '[]'::jsonb end) h
      where coalesce(h->>'to', 'new') = coalesce(c->>'stage', 'new')))
$$;

-- ── 2. The guard: runs on every save, before the stage history trigger from file 15 ──
create or replace function public.ats_state_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_src    text := coalesce(nullif(current_setting('ats.source', true), ''), 'sync');
  v_email  text := coalesce(nullif((auth.jwt() ->> 'email'), ''), new.updated_by);
  v_old    jsonb;
  v_out    jsonb[] := '{}';
  v_seen   text[] := '{}';
  n        jsonb;
  o        jsonb;
  v_id     text;
  v_nst    text;
  v_ost    text;
  v_nt     timestamptz;
  v_ot     timestamptz;
  v_calls  jsonb;
  v_miss   jsonb;
  v_added  timestamptz;
  v_gone   int;
begin
  if new.id <> 'main' or jsonb_typeof(new.data->'candidates') <> 'array' then return new; end if;

  select coalesce(jsonb_object_agg(c->>'id', c), '{}'::jsonb) into v_old
    from jsonb_array_elements(case when tg_op = 'UPDATE' and jsonb_typeof(old.data->'candidates') = 'array'
                                   then old.data->'candidates' else '[]'::jsonb end) c
   where c->>'id' is not null;

  for n in select value from jsonb_array_elements(new.data->'candidates') loop
    v_id := n->>'id';
    if v_id is null or jsonb_typeof(n) <> 'object' then v_out := array_append(v_out, n); continue; end if;
    v_seen := v_seen || v_id;
    o := v_old -> v_id;
    -- Unchanged candidate (most of them on each save): nothing to check
    if o is not null and n = o and n ? 'addedAt' and n ? 'stageAt' then v_out := array_append(v_out, n); continue; end if;
    v_nst := coalesce(n->>'stage', 'new');

    if o is null then
      -- New candidate: stamp the dates with the database clock
      v_added := coalesce(public.ats_ts(n->>'addedAt'), public.ats_ts(n->>'createdAt'), now());
      if v_added > now() then v_added := now(); end if;
      n := n || jsonb_build_object('addedAt', coalesce(n->>'addedAt', to_jsonb(v_added)#>>'{}'),
                                   'stageAt', coalesce(n->>'stageAt', to_jsonb(least(coalesce(public.ats_stage_time(n), now()), now()))#>>'{}'));
    else
      v_ost := coalesce(o->>'stage', 'new');
      -- Date added never changes once saved
      n := n || jsonb_build_object('addedAt', coalesce(o->>'addedAt', n->>'addedAt',
                  to_jsonb(least(coalesce(public.ats_ts(n->>'createdAt'), now()), now()))#>>'{}'));

      if v_nst is distinct from v_ost then
        if v_src in ('app', 'restore') then
          n := n || jsonb_build_object('stageAt', to_jsonb(now())#>>'{}');      -- stage button / drag: always wins
        else
          -- Fix 17: the saved stage date comes from the database clock; dates in the
          -- future (old entries saved with the wrong day) do not count
          v_nt := least(public.ats_stage_time(n), now() + interval '5 minutes');
          v_ot := coalesce(public.ats_ts(o->>'stageAt'), public.ats_stage_time(o), public.ats_ts(o->>'addedAt'));
          if v_ot > now() then v_ot := null; end if;
          if v_nst = 'new' or v_nt is null or (v_ot is not null and v_nt <= v_ot) then
            -- An older copy tried to change the stage: keep the saved stage
            n := n || jsonb_build_object('stage', o->'stage')
                   || jsonb_build_object('stageAt', coalesce(o->'stageAt', 'null'::jsonb));
            if o ? 'stageHistory' then n := n || jsonb_build_object('stageHistory', o->'stageHistory'); end if;
            if o ? 'exitReason' then n := n || jsonb_build_object('exitReason', o->'exitReason'); end if;
            if n->'stage' = 'null'::jsonb then n := n - 'stage'; end if;
            if n->'stageAt' = 'null'::jsonb then n := n - 'stageAt'; end if;
            insert into public.ats_stage_events (candidate_id, from_stage, to_stage, actor, actor_email, source, ok, note)
            values (v_id, v_ost, v_nst, auth.uid(), v_email, v_src, false,
                    'kept ' || v_ost || ': an older copy of the ATS tried to change it');
          else
            n := n || jsonb_build_object('stageAt', to_jsonb(least(v_nt, now()))#>>'{}');
          end if;
        end if;
      elsif not (n ? 'stageAt') or n->>'stageAt' is null then
        n := n || jsonb_build_object('stageAt', coalesce(o->>'stageAt',
                    to_jsonb(least(coalesce(
                      (select max(e.changed_at) from public.ats_stage_events e
                        where e.candidate_id = v_id and e.ok and e.to_stage = v_nst),
                      public.ats_stage_time(n), public.ats_ts(n->>'addedAt'), now()), now()))#>>'{}'));
      end if;

      -- Notes: put back any note this save is missing (unless deleted on purpose)
      if (n->'calls') is distinct from (o->'calls') then
      v_calls := case when jsonb_typeof(n->'calls') = 'array' then n->'calls' else '[]'::jsonb end;
      select coalesce(jsonb_agg(oc order by ord), '[]'::jsonb) into v_miss
        from jsonb_array_elements(case when jsonb_typeof(o->'calls') = 'array' then o->'calls' else '[]'::jsonb end)
             with ordinality t(oc, ord)
       where not exists (select 1 from jsonb_array_elements(v_calls) nc where public.ats_note_key(nc) = public.ats_note_key(oc))
         and not (case when jsonb_typeof(n->'deletedNotes') = 'array' then n->'deletedNotes' else '[]'::jsonb end) ? public.ats_note_key(oc);
      if jsonb_array_length(v_miss) > 0 then
        n := jsonb_set(n, '{calls}', v_calls || v_miss);
        insert into public.ats_stage_events (candidate_id, from_stage, to_stage, actor, actor_email, source, ok, note)
        values (v_id, coalesce(n->>'stage', 'new'), coalesce(n->>'stage', 'new'), auth.uid(), v_email, v_src, false,
                'kept ' || jsonb_array_length(v_miss) || ' note(s) that a save was missing');
      end if;
      end if;
      -- Profile notes text is never blanked by a sync
      if coalesce(o->>'notes', '') <> '' and coalesce(n->>'notes', '') = '' and v_src <> 'restore' then
        n := n || jsonb_build_object('notes', o->'notes');
      end if;
    end if;

    -- Every new note also goes to the ledger
    if o is null or (n->'calls') is distinct from (o->'calls') then
    insert into public.ats_notes (candidate_id, note_key, candidate_name, note_type, note_date, author, notes, note, source)
    select v_id, public.ats_note_key(nc), n->>'name', nc->>'type', nc->>'date', nc->>'author', nc->>'notes', nc, v_src
      from jsonb_array_elements(case when jsonb_typeof(n->'calls') = 'array' then n->'calls' else '[]'::jsonb end) nc
     where jsonb_typeof(nc) = 'object'
       and (o is null or not exists (select 1 from jsonb_array_elements(case when jsonb_typeof(o->'calls') = 'array' then o->'calls' else '[]'::jsonb end) oc
                                      where public.ats_note_key(oc) = public.ats_note_key(nc)))
    on conflict (candidate_id, note_key) do nothing;
    end if;

    v_out := array_append(v_out, n);
  end loop;

  -- Candidates removed by this save: keep a full copy
  insert into public.ats_deleted_candidates (candidate_id, name, data, actor_email)
  select k, v->>'name', v, v_email
    from jsonb_each(v_old) as e(k, v)
   where not (k = any (v_seen));
  get diagnostics v_gone = row_count;

  new.data := jsonb_set(new.data, '{candidates}', coalesce(to_jsonb(v_out), '[]'::jsonb));
  return new;
end;
$$;
drop trigger if exists ats_state_guard on public.ats_state;
-- Name sorts before ats_state_track, so the history trigger logs what was really saved
create trigger ats_state_guard before update on public.ats_state
  for each row execute function public.ats_state_guard();

-- ── 3. Put back lost notes (used below and by the "Recover notes" button in Data Health) ──
create or replace function public.ats_notes_missing()
returns table (candidate_id text, candidate_name text, note_date text, note_type text, author text, preview text, note_key text)
language sql stable security definer set search_path = public as $$
  with cur as (
    select c->>'id' as id, c
      from public.ats_state s, jsonb_array_elements(s.data->'candidates') c
     where s.id = 'main' and c->>'id' is not null
  )
  select n.candidate_id, coalesce(cur.c->>'name', n.candidate_name), n.note_date, n.note_type, n.author,
         left(coalesce(n.notes, ''), 120), n.note_key
    from public.ats_notes n
    join cur on cur.id = n.candidate_id
   where (auth.uid() is null or public.is_team())
     and not exists (select 1 from jsonb_array_elements(case when jsonb_typeof(cur.c->'calls') = 'array' then cur.c->'calls' else '[]'::jsonb end) x
                      where public.ats_note_key(x) = n.note_key)
     and not (case when jsonb_typeof(cur.c->'deletedNotes') = 'array' then cur.c->'deletedNotes' else '[]'::jsonb end) ? n.note_key
   order by n.note_date desc nulls last;
$$;
revoke all on function public.ats_notes_missing() from public, anon;
grant execute on function public.ats_notes_missing() to authenticated;

create or replace function public.ats_notes_restore()
returns int
language plpgsql security definer set search_path = public as $$
declare v_data jsonb; v_cnt int := 0; v_out jsonb := '[]'::jsonb; c jsonb; v_add jsonb;
begin
  if auth.uid() is not null and not public.is_team() then raise exception 'not allowed'; end if;
  select data into v_data from public.ats_state where id = 'main' for update;
  if v_data is null then return 0; end if;
  for c in select value from jsonb_array_elements(v_data->'candidates') loop
    select coalesce(jsonb_agg(n.note order by n.note->>'date', n.first_seen), '[]'::jsonb) into v_add
      from public.ats_notes n
     where n.candidate_id = c->>'id'
       and not exists (select 1 from jsonb_array_elements(case when jsonb_typeof(c->'calls') = 'array' then c->'calls' else '[]'::jsonb end) x
                        where public.ats_note_key(x) = n.note_key)
       and not (case when jsonb_typeof(c->'deletedNotes') = 'array' then c->'deletedNotes' else '[]'::jsonb end) ? n.note_key;
    if jsonb_array_length(v_add) > 0 then
      v_cnt := v_cnt + jsonb_array_length(v_add);
      c := jsonb_set(c, '{calls}', (case when jsonb_typeof(c->'calls') = 'array' then c->'calls' else '[]'::jsonb end) || v_add);
    end if;
    v_out := v_out || jsonb_build_array(c);
  end loop;
  if v_cnt > 0 then
    perform set_config('ats.source', 'restore', true);
    update public.ats_state set data = jsonb_set(data, '{candidates}', v_out), updated_at = now(),
           updated_by = coalesce(auth.jwt() ->> 'email', 'notes restore')
     where id = 'main';
    perform set_config('ats.source', '', true);
  end if;
  return v_cnt;
end $$;
revoke all on function public.ats_notes_restore() from public, anon;
grant execute on function public.ats_notes_restore() to authenticated;

-- ── 4. Live view: one row per candidate with dates and days (read it in Table Editor) ──
create or replace view public.ats_candidates_live with (security_invoker = on) as
select c->>'id'                                   as candidate_id,
       c->>'name'                                 as name,
       coalesce(c->>'stage', 'new')               as stage,
       public.ats_ts(c->>'addedAt')               as added_at,
       public.ats_ts(c->>'stageAt')               as stage_at,
       (((now() at time zone 'America/Mexico_City')::date) - (public.ats_ts(c->>'addedAt') at time zone 'America/Mexico_City')::date) as days_in_pipeline,
       (((now() at time zone 'America/Mexico_City')::date) - (public.ats_ts(c->>'stageAt') at time zone 'America/Mexico_City')::date) as days_in_stage,
       nullif(concat_ws(', ', nullif(c->>'address', ''), nullif(c->>'addressCity', ''),
              nullif(concat_ws(' ', nullif(c->>'addressState', ''), nullif(c->>'addressZip', '')), '')), '') as address,
       c->>'phone' as phone, c->>'email' as email
  from public.ats_state s, jsonb_array_elements(s.data->'candidates') c
 where s.id = 'main';
grant select on public.ats_candidates_live to authenticated;

-- ── 5. Fill the notes ledger from today's data, the Nov 18 backup and the daily copies ──
insert into public.ats_notes (candidate_id, note_key, candidate_name, note_type, note_date, author, notes, note, first_seen, source)
select c->>'id', public.ats_note_key(nc), c->>'name', nc->>'type', nc->>'date', nc->>'author', nc->>'notes', nc,
       coalesce(public.ats_ts(nc->>'date'), now()), src
  from (select data, 'current' as src from public.ats_state where id = 'main'
        union all select data, 'daily copy ' || day from public.ats_daily_history where data is not null
       ) s,
       jsonb_array_elements(case when jsonb_typeof(s.data->'candidates') = 'array' then s.data->'candidates' else '[]'::jsonb end) c,
       jsonb_array_elements(case when jsonb_typeof(c->'calls') = 'array' then c->'calls' else '[]'::jsonb end) nc
 where c->>'id' is not null and jsonb_typeof(nc) = 'object'
on conflict (candidate_id, note_key) do nothing;
do $$ begin
  if to_regclass('public.ats_state_backup_20261118') is not null then
    insert into public.ats_notes (candidate_id, note_key, candidate_name, note_type, note_date, author, notes, note, first_seen, source)
    select c->>'id', public.ats_note_key(nc), c->>'name', nc->>'type', nc->>'date', nc->>'author', nc->>'notes', nc,
           coalesce(public.ats_ts(nc->>'date'), now()), 'backup 2026-11-18'
      from public.ats_state_backup_20261118 b,
           jsonb_array_elements(case when jsonb_typeof(b.data->'candidates') = 'array' then b.data->'candidates' else '[]'::jsonb end) c,
           jsonb_array_elements(case when jsonb_typeof(c->'calls') = 'array' then c->'calls' else '[]'::jsonb end) nc
     where b.id = 'main' and c->>'id' is not null and jsonb_typeof(nc) = 'object'
    on conflict (candidate_id, note_key) do nothing;
  end if;
end $$;

-- ── 6. Stamp "date added" and "stage date" on every candidate (one save, no stage changes) ──
update public.ats_state set data = data, updated_at = now(), updated_by = 'setup 16' where id = 'main';

-- ── 7. Lost notes found (this list is shown below), then put back ──
select * from public.ats_notes_missing();
select public.ats_notes_restore() as notes_put_back;

-- ── Check ────────────────────────────────────────────────────────────────────
select (select count(*) from public.ats_notes)                                   as notes_in_ledger,
       (select count(*) from public.ats_candidates_live)                         as candidates,
       (select count(*) from public.ats_candidates_live where added_at is null)  as missing_added_date,
       (select count(*) from public.ats_candidates_live where stage_at is null)  as missing_stage_date;

-- ── UNDO (only if ever needed; removes the guard, keeps your data, notes and backups) ──
-- drop trigger if exists ats_state_guard on public.ats_state;
-- drop function if exists public.ats_state_guard();
-- RESTORE the whole ATS as it was before this file (ask first; overwrites today's data):
-- update public.ats_state s set data = b.data, updated_at = now() from public.ats_state_backup_20261125 b where s.id = b.id;

-- ┌─────────────────────────────────────────────── from 17_fix_stage_moves.sql
-- 17_fix_stage_moves.sql   (BYD ATS, 2026-11-25)
-- Fixes a problem in file 16: some candidates had a stage date saved in the future
-- (an old entry stored with tomorrow's date), so the database thought your click was
-- "older" and kept the previous stage .
-- What it does:
--   1. Replaces the stage guard so a date in the future never blocks a move.
--   2. Shows the moves that were wrongly kept since file 16 ran, then applies them again
--      (only when the candidate is still in the old stage, and never moves anyone to Sourced).
--   3. Fixes any stage date saved in the future.
-- Run the whole file in Supabase > SQL Editor. Safe to run more than once.

-- ── 1. Stage guard, fixed ──────────────────────────────────────────────────
create or replace function public.ats_state_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_src    text := coalesce(nullif(current_setting('ats.source', true), ''), 'sync');
  v_email  text := coalesce(nullif((auth.jwt() ->> 'email'), ''), new.updated_by);
  v_old    jsonb;
  v_out    jsonb[] := '{}';
  v_seen   text[] := '{}';
  n        jsonb;
  o        jsonb;
  v_id     text;
  v_nst    text;
  v_ost    text;
  v_nt     timestamptz;
  v_ot     timestamptz;
  v_calls  jsonb;
  v_miss   jsonb;
  v_added  timestamptz;
  v_gone   int;
begin
  if new.id <> 'main' or jsonb_typeof(new.data->'candidates') <> 'array' then return new; end if;

  select coalesce(jsonb_object_agg(c->>'id', c), '{}'::jsonb) into v_old
    from jsonb_array_elements(case when tg_op = 'UPDATE' and jsonb_typeof(old.data->'candidates') = 'array'
                                   then old.data->'candidates' else '[]'::jsonb end) c
   where c->>'id' is not null;

  for n in select value from jsonb_array_elements(new.data->'candidates') loop
    v_id := n->>'id';
    if v_id is null or jsonb_typeof(n) <> 'object' then v_out := array_append(v_out, n); continue; end if;
    v_seen := v_seen || v_id;
    o := v_old -> v_id;
    -- Unchanged candidate (most of them on each save): nothing to check
    if o is not null and n = o and n ? 'addedAt' and n ? 'stageAt' then v_out := array_append(v_out, n); continue; end if;
    v_nst := coalesce(n->>'stage', 'new');

    if o is null then
      -- New candidate: stamp the dates with the database clock
      v_added := coalesce(public.ats_ts(n->>'addedAt'), public.ats_ts(n->>'createdAt'), now());
      if v_added > now() then v_added := now(); end if;
      n := n || jsonb_build_object('addedAt', coalesce(n->>'addedAt', to_jsonb(v_added)#>>'{}'),
                                   'stageAt', coalesce(n->>'stageAt', to_jsonb(least(coalesce(public.ats_stage_time(n), now()), now()))#>>'{}'));
    else
      v_ost := coalesce(o->>'stage', 'new');
      -- Date added never changes once saved
      n := n || jsonb_build_object('addedAt', coalesce(o->>'addedAt', n->>'addedAt',
                  to_jsonb(least(coalesce(public.ats_ts(n->>'createdAt'), now()), now()))#>>'{}'));

      if v_nst is distinct from v_ost then
        if v_src in ('app', 'restore') then
          n := n || jsonb_build_object('stageAt', to_jsonb(now())#>>'{}');      -- stage button / drag: always wins
        else
          -- Fix 17: the saved stage date comes from the database clock; dates in the
          -- future (old entries saved with the wrong day) do not count
          v_nt := least(public.ats_stage_time(n), now() + interval '5 minutes');
          v_ot := coalesce(public.ats_ts(o->>'stageAt'), public.ats_stage_time(o), public.ats_ts(o->>'addedAt'));
          if v_ot > now() then v_ot := null; end if;
          if v_nst = 'new' or v_nt is null or (v_ot is not null and v_nt <= v_ot) then
            -- An older copy tried to change the stage: keep the saved stage
            n := n || jsonb_build_object('stage', o->'stage')
                   || jsonb_build_object('stageAt', coalesce(o->'stageAt', 'null'::jsonb));
            if o ? 'stageHistory' then n := n || jsonb_build_object('stageHistory', o->'stageHistory'); end if;
            if o ? 'exitReason' then n := n || jsonb_build_object('exitReason', o->'exitReason'); end if;
            if n->'stage' = 'null'::jsonb then n := n - 'stage'; end if;
            if n->'stageAt' = 'null'::jsonb then n := n - 'stageAt'; end if;
            insert into public.ats_stage_events (candidate_id, from_stage, to_stage, actor, actor_email, source, ok, note)
            values (v_id, v_ost, v_nst, auth.uid(), v_email, v_src, false,
                    'kept ' || v_ost || ': an older copy of the ATS tried to change it');
          else
            n := n || jsonb_build_object('stageAt', to_jsonb(least(v_nt, now()))#>>'{}');
          end if;
        end if;
      elsif not (n ? 'stageAt') or n->>'stageAt' is null then
        n := n || jsonb_build_object('stageAt', coalesce(o->>'stageAt',
                    to_jsonb(least(coalesce(
                      (select max(e.changed_at) from public.ats_stage_events e
                        where e.candidate_id = v_id and e.ok and e.to_stage = v_nst),
                      public.ats_stage_time(n), public.ats_ts(n->>'addedAt'), now()), now()))#>>'{}'));
      end if;

      -- Notes: put back any note this save is missing (unless deleted on purpose)
      if (n->'calls') is distinct from (o->'calls') then
      v_calls := case when jsonb_typeof(n->'calls') = 'array' then n->'calls' else '[]'::jsonb end;
      select coalesce(jsonb_agg(oc order by ord), '[]'::jsonb) into v_miss
        from jsonb_array_elements(case when jsonb_typeof(o->'calls') = 'array' then o->'calls' else '[]'::jsonb end)
             with ordinality t(oc, ord)
       where not exists (select 1 from jsonb_array_elements(v_calls) nc where public.ats_note_key(nc) = public.ats_note_key(oc))
         and not (case when jsonb_typeof(n->'deletedNotes') = 'array' then n->'deletedNotes' else '[]'::jsonb end) ? public.ats_note_key(oc);
      if jsonb_array_length(v_miss) > 0 then
        n := jsonb_set(n, '{calls}', v_calls || v_miss);
        insert into public.ats_stage_events (candidate_id, from_stage, to_stage, actor, actor_email, source, ok, note)
        values (v_id, coalesce(n->>'stage', 'new'), coalesce(n->>'stage', 'new'), auth.uid(), v_email, v_src, false,
                'kept ' || jsonb_array_length(v_miss) || ' note(s) that a save was missing');
      end if;
      end if;
      -- Profile notes text is never blanked by a sync
      if coalesce(o->>'notes', '') <> '' and coalesce(n->>'notes', '') = '' and v_src <> 'restore' then
        n := n || jsonb_build_object('notes', o->'notes');
      end if;
    end if;

    -- Every new note also goes to the ledger
    if o is null or (n->'calls') is distinct from (o->'calls') then
    insert into public.ats_notes (candidate_id, note_key, candidate_name, note_type, note_date, author, notes, note, source)
    select v_id, public.ats_note_key(nc), n->>'name', nc->>'type', nc->>'date', nc->>'author', nc->>'notes', nc, v_src
      from jsonb_array_elements(case when jsonb_typeof(n->'calls') = 'array' then n->'calls' else '[]'::jsonb end) nc
     where jsonb_typeof(nc) = 'object'
       and (o is null or not exists (select 1 from jsonb_array_elements(case when jsonb_typeof(o->'calls') = 'array' then o->'calls' else '[]'::jsonb end) oc
                                      where public.ats_note_key(oc) = public.ats_note_key(nc)))
    on conflict (candidate_id, note_key) do nothing;
    end if;

    v_out := array_append(v_out, n);
  end loop;

  -- Candidates removed by this save: keep a full copy
  insert into public.ats_deleted_candidates (candidate_id, name, data, actor_email)
  select k, v->>'name', v, v_email
    from jsonb_each(v_old) as e(k, v)
   where not (k = any (v_seen));
  get diagnostics v_gone = row_count;

  new.data := jsonb_set(new.data, '{candidates}', coalesce(to_jsonb(v_out), '[]'::jsonb));
  return new;
end;
$$;
drop trigger if exists ats_state_guard on public.ats_state;
create trigger ats_state_guard before update on public.ats_state
  for each row execute function public.ats_state_guard();

-- ── 2. Moves that were wrongly kept since file 16 ran: list, then apply again ──
begin;
create temporary table _redo on commit drop as
select distinct on (e.candidate_id) e.candidate_id, e.from_stage, e.to_stage, e.changed_at, e.actor_email
  from public.ats_stage_events e
 where e.ok = false and e.note like 'kept %an older copy%'
   and e.to_stage is not null and e.to_stage <> 'new'
   and e.changed_at > now() - interval '3 days'
 order by e.candidate_id, e.changed_at desc;

select r.candidate_id, c->>'name' as name, r.from_stage as stayed_in, r.to_stage as you_moved_to,
       r.changed_at at time zone 'America/Mexico_City' as when_cdmx
  from _redo r
  join public.ats_state s on s.id = 'main'
  cross join lateral jsonb_array_elements(s.data->'candidates') c
 where c->>'id' = r.candidate_id and coalesce(c->>'stage', 'new') = r.from_stage
 order by r.changed_at;

select set_config('ats.source', 'app', true);
update public.ats_state s
   set data = jsonb_set(s.data, '{candidates}', (
         select jsonb_agg(case when r.candidate_id is not null and coalesce(c->>'stage', 'new') = r.from_stage
                               then c || jsonb_build_object('stage', r.to_stage) else c end order by ord)
           from jsonb_array_elements(s.data->'candidates') with ordinality t(c, ord)
           left join _redo r on r.candidate_id = c->>'id')),
       updated_at = now(), updated_by = 'fix 17'
 where s.id = 'main' and exists (select 1 from _redo);
select set_config('ats.source', '', true);
commit;

-- ── 3. No stage date or date added in the future ────────────────────────────
update public.ats_state s
   set data = jsonb_set(s.data, '{candidates}', (
         select jsonb_agg(case
                  when public.ats_ts(c->>'stageAt') > now() or public.ats_ts(c->>'addedAt') > now()
                  then c || jsonb_build_object(
                         'stageAt', to_jsonb(least(coalesce(public.ats_ts(c->>'stageAt'), now()), now()))#>>'{}',
                         'addedAt', to_jsonb(least(coalesce(public.ats_ts(c->>'addedAt'), now()), now()))#>>'{}')
                  else c end order by ord)
           from jsonb_array_elements(s.data->'candidates') with ordinality t(c, ord))),
       updated_at = now(), updated_by = 'fix 17'
 where s.id = 'main'
   and exists (select 1 from jsonb_array_elements(s.data->'candidates') c
                where public.ats_ts(c->>'stageAt') > now() or public.ats_ts(c->>'addedAt') > now());

-- ── Check: moves blocked in the last hour (should be 0 from now on, except real old copies) ──
select count(*) as moves_kept_last_hour from public.ats_stage_events
 where ok = false and note like 'kept %an older copy%' and changed_at > now() - interval '1 hour';

-- ┌─────────────────────────────────────────────── permisos de la API
-- Los proyectos nuevos de Supabase ya no dan acceso a las tablas de "public" por defecto:
-- sin estos permisos el ATS responde "permission denied" (42501).
-- Las reglas de seguridad (RLS) de arriba siguen decidiendo qué puede ver cada persona.
grant usage on schema public to anon, authenticated, service_role;
revoke all on all tables in schema public from anon, authenticated;
grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;

grant select, insert, update, delete on
  public.vacancies, public.candidates, public.interactions, public.applications,
  public.events, public.ats_state to authenticated;
grant select on
  public.team_members, public.ats_daily_history, public.ats_stage_events,
  public.ats_notes, public.ats_deleted_candidates, public.ats_candidates_live to authenticated;
grant select, insert on public.audit_log to authenticated;

-- Público (sin sesión): enviar una solicitud y ver solo los datos publicables de vacantes abiertas
grant insert on public.applications to anon;
grant select (id, ats_id, title, department, location, headcount, status, salary_offer, is_public, ad, created_at, updated_at)
  on public.vacancies to anon;

grant execute on function public.is_team() to anon, authenticated;
grant execute on function public.ats_note_key(jsonb), public.ats_ts(text), public.ats_stage_time(jsonb) to authenticated;

-- ── Revisión final: 14 tablas, todas con rls = true ──
select relname as tabla, relrowsecurity as rls from pg_class
 where relnamespace = 'public'::regnamespace and relkind = 'r' order by 1;
