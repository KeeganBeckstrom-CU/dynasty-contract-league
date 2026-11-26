-- Dynasty contract league: core schema
create extension if not exists pgcrypto;

create table if not exists profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'Owner',
  created_at timestamptz not null default now()
);

create table if not exists leagues (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  join_code text not null unique default upper(substr(encode(gen_random_bytes(4),'hex'),1,6)),
  commissioner uuid not null references auth.users(id),
  season int not null default 2026,
  phase text not null default 'setup' check (phase in ('setup','draft','season','fa')),
  team_count int not null default 12 check (team_count between 4 and 16),
  cap int not null default 1000,
  roster_size int not null default 28,
  min_salary int not null default 1,
  max_salary int not null default 250,
  created_at timestamptz not null default now()
);

create table if not exists league_members (
  league_id uuid not null references leagues(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  team_name text not null default 'My Team',
  slot int,
  primary key (league_id, user_id)
);

create table if not exists players (
  id text primary key,            -- nflverse gsis id or fallback key
  name text not null,
  pos text not null check (pos in ('QB','RB','WR','TE')),
  nfl_team text not null,
  age int,
  jersey int,
  status text,
  ppg numeric, games int, ppg_prev numeric, games_prev int
);

create table if not exists contracts (
  id uuid primary key default gen_random_uuid(),
  league_id uuid not null references leagues(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  player_id text not null references players(id),
  salary int not null check (salary >= 0),
  years_left int not null check (years_left >= 0),
  acquired text not null default 'signed' check (acquired in ('draft','signed','fa','tag','trade')),
  signed_season int not null,
  unique (league_id, player_id)
);

create table if not exists dead_money (
  id uuid primary key default gen_random_uuid(),
  league_id uuid not null references leagues(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  player_name text not null,
  salary int not null,
  years_left int not null
);

create table if not exists draft_picks (
  league_id uuid not null references leagues(id) on delete cascade,
  pick_no int not null,
  round int not null,
  user_id uuid not null references auth.users(id),
  player_id text references players(id),
  primary key (league_id, pick_no)
);

create table if not exists offers (
  league_id uuid not null references leagues(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  player_id text not null references players(id),
  season int not null,
  phase text not null,
  used int not null default 0,
  primary key (league_id, user_id, player_id, season, phase)
);

create table if not exists trades (
  id uuid primary key default gen_random_uuid(),
  league_id uuid not null references leagues(id) on delete cascade,
  proposer uuid not null references auth.users(id),
  receiver uuid not null references auth.users(id),
  give_players text[] not null default '{}',
  get_players text[] not null default '{}',
  give_cash int not null default 0,
  get_cash int not null default 0,
  status text not null default 'pending' check (status in ('pending','accepted','rejected','cancelled')),
  created_at timestamptz not null default now()
);

create table if not exists matchups (
  league_id uuid not null references leagues(id) on delete cascade,
  season int not null,
  week int not null,
  home uuid not null references auth.users(id),
  away uuid not null references auth.users(id),
  home_pts numeric not null default 0,
  away_pts numeric not null default 0,
  primary key (league_id, season, week, home)
);

create table if not exists player_week_stats (
  season int not null,
  week int not null,
  player_id text not null references players(id),
  pts numeric not null default 0,
  primary key (season, week, player_id)
);

-- Row level security: members see their league; users write only their own rows.
alter table profiles enable row level security;
alter table leagues enable row level security;
alter table league_members enable row level security;
alter table players enable row level security;
alter table contracts enable row level security;
alter table dead_money enable row level security;
alter table draft_picks enable row level security;
alter table offers enable row level security;
alter table trades enable row level security;
alter table matchups enable row level security;
alter table player_week_stats enable row level security;

create or replace function is_member(lid uuid) returns boolean
language sql security definer stable as $$
  select exists(select 1 from league_members where league_id = lid and user_id = auth.uid());
$$;

create policy "profiles read" on profiles for select to authenticated using (true);
create policy "profiles write own" on profiles for all to authenticated using (id = auth.uid()) with check (id = auth.uid());

create policy "leagues read members" on leagues for select to authenticated using (is_member(id));
create policy "leagues create" on leagues for insert to authenticated with check (commissioner = auth.uid());
create policy "leagues update commissioner" on leagues for update to authenticated using (commissioner = auth.uid());

create policy "members read" on league_members for select to authenticated using (is_member(league_id));
create policy "members join self" on league_members for insert to authenticated with check (user_id = auth.uid());
create policy "members update own" on league_members for update to authenticated using (user_id = auth.uid());

create policy "players read" on players for select to authenticated using (true);
create policy "week stats read" on player_week_stats for select to authenticated using (true);

create policy "contracts read" on contracts for select to authenticated using (is_member(league_id));
create policy "dead money read" on dead_money for select to authenticated using (is_member(league_id));
create policy "picks read" on draft_picks for select to authenticated using (is_member(league_id));
create policy "offers read own" on offers for select to authenticated using (user_id = auth.uid());
create policy "trades read" on trades for select to authenticated using (is_member(league_id));
create policy "matchups read" on matchups for select to authenticated using (is_member(league_id));

-- Writes to contracts, picks, offers, trades and matchups go through functions (next step) that enforce the rules.
