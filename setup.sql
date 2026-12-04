-- ============================================================
-- FUTES ELECTION PORTAL: DATABASE SETUP
-- Paste this whole file into Supabase > SQL Editor > New query, then press Run.
-- ============================================================

-- Upgrade an existing installation before creating or recreating objects.
do $migration$
begin
  if to_regclass('public.settings') is not null then
    execute 'alter table settings add column if not exists logo text';
    execute 'alter table settings add column if not exists flyer_line text default ''Congratulations to our newly elected leader''';
    execute 'alter table settings add column if not exists declared boolean default false';
    execute 'alter table settings add column if not exists declared_at timestamptz';
    execute 'update settings set flyer_line = ''Congratulations to our newly elected leader'' where id = 1 and (flyer_line is null or btrim(flyer_line) = '''')';
  end if;
  if to_regclass('public.voters') is not null then
    execute 'alter table voters add column if not exists name text';
  end if;
  if to_regprocedure('public.check_voter(text)') is not null then
    execute 'drop function if exists public.check_voter(text)';
  end if;
  if to_regprocedure('public.cast_vote(text,jsonb)') is not null then
    execute 'drop function if exists public.cast_vote(text,jsonb)';
  end if;
end
$migration$;

notify pgrst, 'reload schema';

-- 1. TABLES (think of each one as a spreadsheet)
create table if not exists settings (                       -- one row: the committee's settings
  id int primary key default 1 check (id = 1),
  school text default 'Futes',
  dept text default 'Department of Software Engineering',
  title text default 'Departmental Election',
  color text default '#1b365d',
  logo text default '',
  flyer_line text default 'Congratulations to our newly elected leader',
  opens timestamptz,                          -- voting start time
  closes timestamptz,                         -- voting end time
  open boolean default false,                 -- the manual open/close switch
  released boolean default false,             -- are results visible to students?
  declared boolean default false,
  declared_at timestamptz
);
insert into settings (id) values (1) on conflict (id) do nothing;

create table if not exists posts (id uuid primary key default gen_random_uuid(), name text not null, created timestamptz default now());
create table if not exists candidates (id uuid primary key default gen_random_uuid(), post_id uuid references posts(id) on delete cascade, name text not null, bio text default '', photo text default '');
create table if not exists voters (matric text primary key, name text default '', voted boolean default false);
create table if not exists votes (id uuid primary key default gen_random_uuid(), picks jsonb not null);   -- no matric number, so votes stay secret
create table if not exists admins (user_id uuid primary key references auth.users(id) on delete cascade);
create table if not exists log (id bigserial primary key, at timestamptz default now(), who text, action text);

-- 2. HELPER FUNCTIONS
create or replace function is_admin() returns boolean language sql security definer stable set search_path = public as
$$ select exists (select 1 from admins where user_id = auth.uid()) $$;

create or replace function voting_open() returns boolean language sql security definer stable set search_path = public as
$$ select open and (opens is null or now() >= opens) and (closes is null or now() <= closes) from settings where id = 1 $$;

create or replace function voting_started() returns boolean language sql security definer stable set search_path = public as
$$ select (select open from settings where id = 1) or exists (select 1 from votes) $$;

-- 3. SECURITY RULES (who may read or change what)
alter table settings enable row level security;
alter table posts enable row level security;
alter table candidates enable row level security;
alter table voters enable row level security;
alter table votes enable row level security;
alter table admins enable row level security;
alter table log enable row level security;

drop policy if exists "anyone reads settings" on settings;
create policy "anyone reads settings" on settings for select using (true);
drop policy if exists "admins change settings" on settings;
create policy "admins change settings" on settings for update using (is_admin());

drop policy if exists "anyone reads posts" on posts;
create policy "anyone reads posts" on posts for select using (true);
drop policy if exists "admins edit posts before voting" on posts;
create policy "admins edit posts before voting" on posts for all using (is_admin() and not voting_started()) with check (is_admin() and not voting_started());

drop policy if exists "anyone reads candidates" on candidates;
create policy "anyone reads candidates" on candidates for select using (true);
drop policy if exists "admins edit candidates before voting" on candidates;
create policy "admins edit candidates before voting" on candidates for all using (is_admin() and not voting_started()) with check (is_admin() and not voting_started());

drop policy if exists "admins read voters" on voters;
create policy "admins read voters" on voters for select using (is_admin());
drop policy if exists "admins edit voters before voting" on voters;
create policy "admins edit voters before voting" on voters for all using (is_admin() and not voting_started()) with check (is_admin() and not voting_started());

create or replace function update_voter_details(old_matric text, new_matric text, new_name text) returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Not allowed'; end if;
  if new_matric is null or btrim(new_matric) = '' then raise exception 'Matric number is required'; end if;
  update voters set matric = btrim(new_matric), name = btrim(new_name) where matric = old_matric;
  if not found then raise exception 'Voter not found'; end if;
end $$;

drop policy if exists "admins read votes" on votes;
create policy "admins read votes" on votes for select using (is_admin());      -- students can never read votes
drop policy if exists "admins see own admin row" on admins;
create policy "admins see own admin row" on admins for select using (user_id = auth.uid());
drop policy if exists "admins read log" on log;
create policy "admins read log" on log for select using (is_admin());
drop policy if exists "admins write log" on log;
create policy "admins write log" on log for insert with check (is_admin());     -- no update or delete rule, so the log cannot be edited

-- 4. WHAT STUDENTS ARE ALLOWED TO DO (only these three actions)
create or replace function check_voter(m text, n text default '') returns text language plpgsql security definer set search_path = public as $$
declare
  v voters%rowtype;
  registered_names text[];
  entered_names text[];
begin
  select * into v from voters where upper(matric) = upper(trim(m));
  if not found then return 'unknown'; end if;
  if v.name is not null and btrim(v.name) <> '' and btrim(n) <> '' then
    registered_names := regexp_split_to_array(lower(btrim(v.name)), '\s+');
    entered_names := regexp_split_to_array(lower(btrim(n)), '\s+');
    if registered_names <> entered_names
       and not (
         array_length(entered_names, 1) = 2
         and array_length(registered_names, 1) >= 2
         and (
           (entered_names[1] = registered_names[1]
             and entered_names[2] = registered_names[array_length(registered_names, 1)])
           or
           (entered_names[2] = registered_names[1]
             and entered_names[1] = registered_names[array_length(registered_names, 1)])
         )
       ) then return 'unknown'; end if;
  end if;
  if v.voted then return 'voted'; end if;
  if not voting_open() then return 'closed'; end if;
  return 'ok';
end $$;

create or replace function cast_vote(m text, n text default '', picks jsonb default '{}'::jsonb) returns text language plpgsql security definer set search_path = public as $$
declare r text;
begin
  r := check_voter(m, n);
  if r <> 'ok' then return r; end if;
  update voters set voted = true where upper(matric) = upper(trim(m)) and voted = false;   -- marks the number as used
  if not found then return 'voted'; end if;
  insert into votes (picks) values (picks);                                                 -- stores the vote without the number
  return 'ok';
end $$;

create or replace function get_results() returns table (post_id uuid, candidate_id uuid, n bigint) language plpgsql security definer set search_path = public as $$
begin
  if not (is_admin() or (select released from settings where id = 1)) then return; end if;
  return query select p.key::uuid, p.value::uuid, count(*) from votes, jsonb_each_text(votes.picks) as p group by p.key, p.value;
end $$;

-- 5. COMMITTEE ONLY: clear test votes (refused while voting is open)
create or replace function reset_election() returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Not allowed'; end if;
  if voting_open() then raise exception 'Close voting first'; end if;
  delete from votes where true;
  update voters set voted = false where true;
  update settings set open = false, released = false, declared = false, declared_at = null where id = 1;
end $$;

-- 5b. COMMITTEE ONLY: declare or withdraw winners
create or replace function declare_winners(on_off boolean) returns text language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Not allowed'; end if;
  if on_off then
    if voting_open() then raise exception 'Close voting first'; end if;
    if not exists (select 1 from votes) then raise exception 'At least one vote is required'; end if;
    update settings set declared = true, declared_at = now(), released = true where id = 1;
  else
    update settings set declared = false, declared_at = null, released = false where id = 1;
  end if;
  return 'ok';
end $$;

-- 6. PRACTICE VOTER LIST (imaginary matric numbers 2501050300 to 2501050376)
insert into voters (matric) select (2501050300 + g)::text from generate_series(0, 76) g
on conflict (matric) do nothing;

-- ============================================================
-- LATER, after you create the two committee accounts (see SETUP-GUIDE, step 4),
-- run this in a NEW query to make them committee members:
--
-- insert into admins (user_id)
-- select id from auth.users
-- where email in ('hod-sen@futes-election.com', 'governor-sen@futes-election.com');
-- ============================================================
