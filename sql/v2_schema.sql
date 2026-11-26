-- ===== v2 schema: server-side rules =====
create extension if not exists pg_net;
create extension if not exists pg_cron;

-- old helpers that trusted the browser
drop function if exists sign_free_agent(uuid,text,int,int);
drop function if exists log_offer(uuid,text);
drop function if exists create_league(text,text,int,int,int);

-- close direct-write doors: every write goes through functions
drop policy if exists "leagues create" on leagues;
drop policy if exists "leagues update commissioner" on leagues;
drop policy if exists "members join self" on league_members;
drop policy if exists "members update own" on league_members;
drop policy if exists "trades read" on trades;

alter table players add column if not exists espn_id text unique;

create table if not exists player_asks(
  player_id text primary key references players(id) on delete cascade,
  b1 numeric not null, b2 numeric not null, b3 numeric not null, b4 numeric not null, b5 numeric not null,
  flex numeric not null);
create table if not exists tag_prices(pos text primary key, amount int not null);

alter table leagues add column if not exists pick_seconds int not null default 120;
alter table leagues add column if not exists pick_deadline timestamptz;
alter table leagues add column if not exists start_week int not null default 1;
alter table leagues add column if not exists reg_end int not null default 14;
alter table leagues add column if not exists champion uuid;

alter table league_members add column if not exists autodraft boolean not null default false;
alter table league_members add column if not exists tag_season int;

alter table contracts add column if not exists next_salary int;
alter table contracts add column if not exists next_years int;
alter table contracts add column if not exists next_tag boolean not null default false;
alter table contracts drop constraint if exists contracts_acquired_check;
alter table contracts add constraint contracts_acquired_check check (acquired in ('draft','signed','fa','tag','trade','extension'));
create unique index if not exists contracts_one_owner on contracts(league_id, player_id);

create table if not exists negotiations(
  league_id uuid not null references leagues(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  player_id text not null references players(id),
  season int not null, phase text not null,
  used int not null default 0, low int not null default 0, walked boolean not null default false,
  mark numeric not null default 1, counter_amt int, counter_yrs int,
  hist jsonb not null default '[]',
  primary key (league_id, user_id, player_id, season, phase));

create table if not exists lineups(
  league_id uuid not null references leagues(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  season int not null, week int not null, slot text not null, player_id text references players(id),
  primary key (league_id, user_id, season, week, slot));

create table if not exists nfl_games(
  event_id text primary key, season int not null, week int not null,
  home text not null, away text not null, kickoff timestamptz not null,
  state text not null default 'pre', completed boolean not null default false,
  home_score int, away_score int, finalized boolean not null default false, pulled_at timestamptz);
create index if not exists nfl_games_sw on nfl_games(season, week);

alter table player_week_stats add column if not exists stats jsonb;
alter table player_week_stats add column if not exists event_id text;

alter table matchups add column if not exists kind text not null default 'reg';

create table if not exists espn_requests(id bigint primary key, kind text not null, ref text, created timestamptz not null default now());
create table if not exists espn_unmatched(espn_id text primary key, name text, team text, seen timestamptz default now());

alter table trades drop column if exists give_cash;
alter table trades drop column if exists get_cash;
alter table trades add column if not exists note text;

-- RLS for new tables
alter table player_asks enable row level security;
alter table tag_prices enable row level security;
alter table negotiations enable row level security;
alter table lineups enable row level security;
alter table nfl_games enable row level security;
alter table espn_requests enable row level security;
alter table espn_unmatched enable row level security;

drop policy if exists "asks read" on player_asks;
create policy "asks read" on player_asks for select to authenticated using (true);
revoke select on player_asks from anon, authenticated;
grant select (player_id, b1, b2, b3, b4, b5) on player_asks to authenticated;  -- walk-away floor stays hidden
drop policy if exists "tags read" on tag_prices;
create policy "tags read" on tag_prices for select to authenticated using (true);
drop policy if exists "talks read own" on negotiations;
create policy "talks read own" on negotiations for select to authenticated using (user_id = auth.uid());
drop policy if exists "lineups read" on lineups;
create policy "lineups read" on lineups for select to authenticated using (is_member(league_id));
drop policy if exists "games read" on nfl_games;
create policy "games read" on nfl_games for select to authenticated using (true);
create policy "trades read" on trades for select to authenticated
  using (is_member(league_id) and (proposer = auth.uid() or receiver = auth.uid() or status = 'accepted'));
