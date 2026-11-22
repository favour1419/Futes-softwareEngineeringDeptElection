-- ============================================================
-- FUTES ELECTION PORTAL: DATABASE SETUP
-- Paste this whole file into Supabase > SQL Editor > New query, then press Run.
-- ============================================================

-- 1. TABLES (think of each one as a spreadsheet)
create table settings (                       -- one row: the committee's settings
  id int primary key default 1 check (id = 1),
  school text default 'Futes',
  dept text default 'Department of Software Engineering',
  title text default 'Departmental Election',
  color text default '#1b365d',
  logo text default '',
  opens timestamptz,                          -- voting start time
  closes timestamptz,                         -- voting end time
  open boolean default false,                 -- the manual open/close switch
  released boolean default false              -- are results visible to students?
);
insert into settings (id) values (1);

create table posts (id uuid primary key default gen_random_uuid(), name text not null, created timestamptz default now());
create table candidates (id uuid primary key default gen_random_uuid(), post_id uuid references posts(id) on delete cascade, name text not null, bio text default '', photo text default '');
create table voters (matric text primary key, voted boolean default false);
create table votes (id uuid primary key default gen_random_uuid(), picks jsonb not null);   -- no matric number, so votes stay secret
create table admins (user_id uuid primary key references auth.users(id) on delete cascade);
create table log (id bigserial primary key, at timestamptz default now(), who text, action text);

-- 2. HELPER FUNCTIONS
create function is_admin() returns boolean language sql security definer stable set search_path = public as
$$ select exists (select 1 from admins where user_id = auth.uid()) $$;

create function voting_open() returns boolean language sql security definer stable set search_path = public as
$$ select open and (opens is null or now() >= opens) and (closes is null or now() <= closes) from settings where id = 1 $$;

create function voting_started() returns boolean language sql security definer stable set search_path = public as
$$ select (select open from settings where id = 1) or exists (select 1 from votes) $$;

-- 3. SECURITY RULES (who may read or change what)
alter table settings enable row level security;
alter table posts enable row level security;
alter table candidates enable row level security;
alter table voters enable row level security;
alter table votes enable row level security;
alter table admins enable row level security;
alter table log enable row level security;

create policy "anyone reads settings" on settings for select using (true);
create policy "admins change settings" on settings for update using (is_admin());

create policy "anyone reads posts" on posts for select using (true);
create policy "admins edit posts before voting" on posts for all using (is_admin() and not voting_started()) with check (is_admin() and not voting_started());

create policy "anyone reads candidates" on candidates for select using (true);
create policy "admins edit candidates before voting" on candidates for all using (is_admin() and not voting_started()) with check (is_admin() and not voting_started());

create policy "admins read voters" on voters for select using (is_admin());
create policy "admins edit voters before voting" on voters for all using (is_admin() and not voting_started()) with check (is_admin() and not voting_started());

create policy "admins read votes" on votes for select using (is_admin());      -- students can never read votes
create policy "admins see own admin row" on admins for select using (user_id = auth.uid());
create policy "admins read log" on log for select using (is_admin());
create policy "admins write log" on log for insert with check (is_admin());     -- no update or delete rule, so the log cannot be edited

-- 4. WHAT STUDENTS ARE ALLOWED TO DO (only these three actions)
create function check_voter(m text) returns text language plpgsql security definer set search_path = public as $$
declare v voters%rowtype;
begin
  select * into v from voters where upper(matric) = upper(trim(m));
  if not found then return 'unknown'; end if;
  if v.voted then return 'voted'; end if;
  if not voting_open() then return 'closed'; end if;
  return 'ok';
end $$;

create function cast_vote(m text, picks jsonb) returns text language plpgsql security definer set search_path = public as $$
declare r text;
begin
  r := check_voter(m);
  if r <> 'ok' then return r; end if;
  update voters set voted = true where upper(matric) = upper(trim(m)) and voted = false;   -- marks the number as used
  if not found then return 'voted'; end if;
  insert into votes (picks) values (picks);                                                 -- stores the vote without the number
  return 'ok';
end $$;

create function get_results() returns table (post_id uuid, candidate_id uuid, n bigint) language plpgsql security definer set search_path = public as $$
begin
  if not (is_admin() or (select released from settings where id = 1)) then return; end if;
  return query select p.key::uuid, p.value::uuid, count(*) from votes, jsonb_each_text(votes.picks) as p group by p.key, p.value;
end $$;

-- 5. COMMITTEE ONLY: clear test votes (refused while voting is open)
create function reset_election() returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Not allowed'; end if;
  if voting_open() then raise exception 'Close voting first'; end if;
  delete from votes where true;
  update voters set voted = false where true;
  update settings set open = false, released = false where id = 1;
end $$;

-- 6. PRACTICE VOTER LIST (imaginary matric numbers 2501050300 to 2501050376)
insert into voters (matric) select (2501050300 + g)::text from generate_series(0, 76) g;

-- ============================================================
-- LATER, after you create the two committee accounts (see SETUP-GUIDE, step 4),
-- run this in a NEW query to make them committee members:
--
-- insert into admins (user_id)
-- select id from auth.users
-- where email in ('hod-sen@futes-election.com', 'governor-sen@futes-election.com');
-- ============================================================
