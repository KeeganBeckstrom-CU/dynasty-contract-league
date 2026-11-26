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
-- ===== v2 core: pricing, leagues, roster =====
create or replace function norm_name(t text) returns text language sql immutable as $$
  select regexp_replace(regexp_replace(lower(coalesce(t,'')), '\m(jr|sr|ii|iii|iv|v)\M\.?', '', 'g'), '[^a-z]', '', 'g');
$$;
create or replace function espn_team(t text) returns text language sql immutable as $$
  select case t when 'LAR' then 'LA' when 'WSH' then 'WAS' else t end;
$$;

-- a player is locked for a week once his team's game has kicked off
create or replace function player_locked(p_player text, p_season int, p_week int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from nfl_games g join players p on p.id = p_player
    where g.season = p_season and g.week = p_week and (g.home = p.nfl_team or g.away = p.nfl_team) and g.kickoff <= now());
$$;
-- the NFL week in play: first week with an unfinished game
create or replace function nfl_current_week(p_season int) returns int
language sql stable security definer set search_path = public as $$
  select coalesce((select min(week) from nfl_games where season = p_season and not completed),
                  (select max(week) from nfl_games where season = p_season), 1);
$$;
create or replace function week_final(p_season int, p_week int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from nfl_games where season=p_season and week=p_week)
     and not exists(select 1 from nfl_games where season=p_season and week=p_week and not (completed and finalized));
$$;

-- his base price for a length, scaled to the league's cap
create or replace function base_price(l leagues, p_player text, y int) returns numeric
language sql stable security definer set search_path = public as $$
  select (case y when 1 then b1 when 2 then b2 when 3 then b3 when 4 then b4 else b5 end) * l.cap / 1000.0
  from player_asks where player_id = p_player;
$$;
create or replace function ask_price(l leagues, p_player text, y int, p_mark numeric default 1) returns int
language sql stable security definer set search_path = public as $$
  select least(l.max_salary, greatest(l.min_salary, round(base_price(l, p_player, y) * p_mark)::int));
$$;
create or replace function floor_price(l leagues, p_player text, y int, p_mark numeric) returns int
language sql stable security definer set search_path = public as $$
  select least(ask_price(l, p_player, y, p_mark),
               greatest(l.min_salary, round(base_price(l, p_player, y) * a.flex * p_mark)::int))
  from player_asks a where a.player_id = p_player;
$$;

create or replace function team_cap_used(p_league uuid, p_user uuid) returns int
language sql stable security definer set search_path = public as $$
  select coalesce((select sum(salary) from contracts where league_id=p_league and user_id=p_user),0)::int
       + coalesce((select sum(salary) from dead_money where league_id=p_league and user_id=p_user),0)::int;
$$;
create or replace function team_roster_count(p_league uuid, p_user uuid) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from contracts where league_id=p_league and user_id=p_user;
$$;

create or replace function create_league(p_name text, p_team text, p_teams int, p_pick_seconds int, p_start_week int)
returns leagues language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if coalesce(trim(p_name),'') = '' then raise exception 'Give the league a name'; end if;
  if p_teams not in (4,6,8,10,12,14,16) then raise exception 'Team count must be an even number from 4 to 16'; end if;
  insert into leagues(name, commissioner, team_count, cap, roster_size, pick_seconds, start_week, reg_end)
  values (trim(p_name), auth.uid(), p_teams, 1000, 28, greatest(0, coalesce(p_pick_seconds,120)),
          greatest(1, least(17, coalesce(p_start_week,1))),
          case when coalesce(p_start_week,1) <= 11 then 14 else 17 end)
  returning * into l;
  insert into league_members(league_id, user_id, team_name) values (l.id, auth.uid(), coalesce(nullif(trim(p_team),''),'My Team'));
  return l;
end $$;

create or replace function join_league(p_code text, p_team text)
returns leagues language plpgsql security definer set search_path = public as $$
declare l leagues; n int;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  select * into l from leagues where join_code = upper(trim(p_code));
  if l.id is null then raise exception 'No league with that code'; end if;
  if exists(select 1 from league_members where league_id=l.id and user_id=auth.uid()) then return l; end if;
  if l.phase <> 'setup' then raise exception 'This league has already started'; end if;
  select count(*) into n from league_members where league_id = l.id;
  if n >= l.team_count then raise exception 'This league is full'; end if;
  insert into league_members(league_id, user_id, team_name) values (l.id, auth.uid(), coalesce(nullif(trim(p_team),''),'My Team'));
  return l;
end $$;

create or replace function rename_team(p_league uuid, p_team text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if coalesce(trim(p_team),'') = '' then raise exception 'Team name cannot be empty'; end if;
  update league_members set team_name = left(trim(p_team), 40) where league_id = p_league and user_id = auth.uid();
end $$;

create or replace function league_settings(p_league uuid, p_pick_seconds int, p_start_week int)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  select * into l from leagues where id = p_league;
  if l.commissioner is distinct from auth.uid() then raise exception 'Only the commissioner can change settings'; end if;
  update leagues set pick_seconds = greatest(0, p_pick_seconds),
    pick_deadline = case when phase='draft' and p_pick_seconds > 0 then now() + make_interval(secs => p_pick_seconds) else null end,
    start_week = case when phase in ('setup','draft') then greatest(1, least(17, p_start_week)) else start_week end,
    reg_end = case when phase in ('setup','draft') then (case when p_start_week <= 11 then 14 else 17 end) else reg_end end
  where id = p_league;
end $$;

-- players attached to pending trades get pulled from them
create or replace function cancel_trades_with(p_league uuid, p_player text) returns void
language sql security definer set search_path = public as $$
  update trades set status = 'cancelled'
  where league_id = p_league and status = 'pending' and (p_player = any(give_players) or p_player = any(get_players));
$$;

-- remove a player from any lineup slot whose game has not started
create or replace function clear_unlocked_lineups(p_league uuid, p_player text) returns void
language sql security definer set search_path = public as $$
  update lineups lu set player_id = null
  where lu.league_id = p_league and lu.player_id = p_player and not player_locked(p_player, lu.season, lu.week);
$$;

create or replace function release_player(p_league uuid, p_player text)
returns void language plpgsql security definer set search_path = public as $$
declare c contracts; nm text; l leagues;
begin
  select * into l from leagues where id = p_league;
  if l.phase = 'draft' then raise exception 'You cannot release players during the draft'; end if;
  select * into c from contracts where league_id=p_league and player_id=p_player and user_id=auth.uid();
  if c.player_id is null then raise exception 'You do not have this player under contract'; end if;
  select name into nm from players where id = p_player;
  insert into dead_money(league_id,user_id,player_name,salary,years_left) values (p_league, auth.uid(), nm, c.salary, c.years_left);
  delete from contracts where league_id=p_league and player_id=p_player;
  perform cancel_trades_with(p_league, p_player);
  perform clear_unlocked_lineups(p_league, p_player);
end $$;
-- ===== v2 negotiation room, enforced on the server =====
create or replace function sign_contract(l leagues, p_user uuid, p_player text, p_salary int, p_years int, p_mode text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_mode = 'extend' then
    update contracts set next_salary = p_salary, next_years = p_years, next_tag = false
    where league_id = l.id and player_id = p_player and user_id = p_user;
  else
    insert into contracts(league_id,user_id,player_id,salary,years_left,acquired,signed_season)
    values (l.id, p_user, p_player, p_salary, p_years, case when l.phase='fa' then 'fa' else 'signed' end, l.season);
  end if;
  update negotiations set counter_amt = null, counter_yrs = null
  where league_id = l.id and user_id = p_user and player_id = p_player and season = l.season and phase = l.phase;
end $$;

-- which kind of deal this is, with all the eligibility checks
create or replace function talk_mode(l leagues, p_player text) returns text
language plpgsql stable security definer set search_path = public as $$
declare c contracts;
begin
  if not exists(select 1 from players where id = p_player) then raise exception 'Unknown player'; end if;
  if l.phase not in ('season','fa') then raise exception 'Contract talks open after the draft'; end if;
  select * into c from contracts where league_id = l.id and player_id = p_player;
  if c.player_id is null then return 'fa'; end if;
  if c.user_id <> auth.uid() then raise exception 'He is under contract with another team'; end if;
  if l.phase <> 'fa' then raise exception 'You can extend your own players during free agency'; end if;
  if c.years_left > 1 then raise exception 'He still has % years left on his deal', c.years_left; end if;
  if c.next_years is not null then raise exception 'He is already signed for next season'; end if;
  return 'extend';
end $$;

create or replace function check_room(l leagues, p_player text, p_salary int, p_mode text) returns void
language plpgsql stable security definer set search_path = public as $$
declare cur int := 0;
begin
  if p_mode = 'extend' then
    select salary into cur from contracts where league_id = l.id and player_id = p_player;
  elsif team_roster_count(l.id, auth.uid()) >= l.roster_size then
    raise exception 'Your roster is full (% players). Release someone first.', l.roster_size;
  end if;
  if team_cap_used(l.id, auth.uid()) - cur + p_salary > l.cap then
    raise exception 'That is more than your cap space (% left)', l.cap - team_cap_used(l.id, auth.uid()) + cur;
  end if;
end $$;

create or replace function make_offer(p_league uuid, p_player text, p_salary int, p_years int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l leagues; n negotiations; mode text; lim int; A int; F int; c int; first boolean;
  gap numeric; tname text; tpct numeric; nc int; res jsonb; prev int;
begin
  select * into l from leagues where id = p_league;
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  mode := talk_mode(l, p_player);
  if p_years < 1 or p_years > 5 then raise exception 'Contract length must be 1 to 5 years'; end if;
  if p_salary < l.min_salary or p_salary > l.max_salary then raise exception 'Salary must be between $% and $%', l.min_salary, l.max_salary; end if;
  perform check_room(l, p_player, p_salary, mode);

  insert into negotiations(league_id,user_id,player_id,season,phase) values (p_league, auth.uid(), p_player, l.season, l.phase)
  on conflict do nothing;
  select * into n from negotiations where league_id=p_league and user_id=auth.uid() and player_id=p_player and season=l.season and phase=l.phase for update;
  if n.walked then raise exception 'He walked away from you. He will talk again %', case when l.phase='season' then 'in free agency' else 'next season' end; end if;
  lim := case when l.phase = 'season' then 5 else 3 end;
  if n.used >= lim then raise exception 'You are out of offers for him until the next reset'; end if;

  n.used := n.used + 1;
  A := ask_price(l, p_player, p_years, n.mark);
  F := floor_price(l, p_player, p_years, n.mark);
  first := jsonb_array_length(n.hist) = 0;
  c := case when n.counter_amt is not null
       then round(n.counter_amt::numeric * A / nullif(ask_price(l, p_player, n.counter_yrs, n.mark),0))::int end;

  if p_salary >= A then
    res := jsonb_build_object('k','ok','line', case when first then 'signFirst' else 'sign' end);
  elsif c is not null and p_salary >= c then
    res := jsonb_build_object('k','ok','line','sign');
  elsif p_salary < F then
    gap := (F - p_salary)::numeric / A;
    if gap <= .10 then tname := 'Lowball'; tpct := .05;
    elsif gap <= .25 then tname := 'Disrespectful'; tpct := .10;
    else tname := 'Insulting'; tpct := .20; end if;
    n.low := n.low + 1;
    n.mark := n.mark * (1 + tpct);
    if n.low >= 2 then
      n.walked := true; n.counter_amt := null; n.counter_yrs := null;
      res := jsonb_build_object('k','walk','tier',tname,'pct',tpct);
    else
      n.counter_amt := case when c is not null then least(l.max_salary, round(c * (1 + tpct))::int)
                            else ask_price(l, p_player, p_years, n.mark) end;
      n.counter_yrs := p_years;
      res := jsonb_build_object('k','low','tier',tname,'pct',tpct,'c',n.counter_amt);
    end if;
  else
    prev := coalesce(c, A);
    nc := greatest(F, round(p_salary + (prev - p_salary) * .5)::int);
    if nc - p_salary <= greatest(2, A * .02) then
      res := jsonb_build_object('k','ok','line','close');
    else
      n.counter_amt := nc; n.counter_yrs := p_years;
      res := jsonb_build_object('k','counter','c',nc);
    end if;
  end if;

  res := res || jsonb_build_object('a',p_salary,'y',p_years,'t',now());
  update negotiations set used=n.used, low=n.low, walked=n.walked, mark=n.mark, counter_amt=n.counter_amt,
    counter_yrs=n.counter_yrs, hist = hist || jsonb_build_array(res)
  where league_id=p_league and user_id=auth.uid() and player_id=p_player and season=l.season and phase=l.phase;
  if res->>'k' = 'ok' then perform sign_contract(l, auth.uid(), p_player, p_salary, p_years, mode); end if;
  return res || jsonb_build_object('left', lim - n.used);
end $$;

create or replace function take_counter(p_league uuid, p_player text, p_years int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l leagues; n negotiations; mode text; c int; res jsonb;
begin
  select * into l from leagues where id = p_league;
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  mode := talk_mode(l, p_player);
  select * into n from negotiations where league_id=p_league and user_id=auth.uid() and player_id=p_player and season=l.season and phase=l.phase for update;
  if n.counter_amt is null or n.walked then raise exception 'There is no counter on the table'; end if;
  if p_years < 1 or p_years > 5 then raise exception 'Contract length must be 1 to 5 years'; end if;
  c := round(n.counter_amt::numeric * ask_price(l, p_player, p_years, n.mark) / nullif(ask_price(l, p_player, n.counter_yrs, n.mark),0))::int;
  perform check_room(l, p_player, c, mode);
  res := jsonb_build_object('k','ok','line','sign','take',true,'a',c,'y',p_years,'t',now());
  update negotiations set hist = hist || jsonb_build_array(res)
  where league_id=p_league and user_id=auth.uid() and player_id=p_player and season=l.season and phase=l.phase;
  perform sign_contract(l, auth.uid(), p_player, c, p_years, mode);
  return res;
end $$;

-- franchise tag: one per team per offseason, on your own expiring player, one year at the position's tag price
create or replace function use_tag(p_league uuid, p_player text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l leagues; c contracts; m league_members; amt int; v_pos text;
begin
  select * into l from leagues where id = p_league;
  select * into m from league_members where league_id = p_league and user_id = auth.uid();
  if m.user_id is null then raise exception 'You are not in this league'; end if;
  if l.phase <> 'fa' then raise exception 'The franchise tag is used in free agency'; end if;
  if m.tag_season = l.season then raise exception 'You already used your tag this offseason'; end if;
  select * into c from contracts where league_id = p_league and player_id = p_player and user_id = auth.uid();
  if c.player_id is null then raise exception 'You can only tag your own players'; end if;
  if c.years_left > 1 then raise exception 'You can only tag a player in the last year of his deal'; end if;
  if c.next_years is not null then raise exception 'He is already signed for next season'; end if;
  select p.pos into v_pos from players p where p.id = p_player;
  select round(amount * l.cap / 1000.0)::int into amt from tag_prices where tag_prices.pos = v_pos;
  if team_cap_used(p_league, auth.uid()) - c.salary + amt > l.cap then raise exception 'The tag ($%) does not fit under your cap', amt; end if;
  update contracts set next_salary = amt, next_years = 1, next_tag = true where league_id = p_league and player_id = p_player;
  update league_members set tag_season = l.season where league_id = p_league and user_id = auth.uid();
  return jsonb_build_object('k','ok','tag',true,'a',amt,'y',1);
end $$;
-- ===== v2 draft: snake order, pick clock, auto-draft =====
create or replace function make_schedule(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues; arr uuid[]; n int; w int; r int; k int; rot uuid[]; a uuid; b uuid;
begin
  select * into l from leagues where id = p_league;
  select array_agg(user_id order by slot, user_id) into arr from league_members where league_id = p_league;
  n := array_length(arr,1);
  delete from matchups where league_id = p_league and season = l.season;
  for w in l.start_week..l.reg_end loop
    r := (w - l.start_week) % (n - 1);
    -- circle method: first team fixed, the rest rotate r places
    rot := array[arr[1]];
    for k in 0..n-2 loop rot := rot || arr[2 + ((k + r) % (n - 1))]; end loop;
    for k in 1..n/2 loop
      a := rot[k]; b := rot[n + 1 - k];
      if (r + k) % 2 = 0 then
        insert into matchups(league_id, season, week, home, away, kind) values (p_league, l.season, w, a, b, 'reg');
      else
        insert into matchups(league_id, season, week, home, away, kind) values (p_league, l.season, w, b, a, 'reg');
      end if;
    end loop;
  end loop;
end $$;

create or replace function finish_draft(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues; wk int;
begin
  select * into l from leagues where id = p_league;
  -- a league drafted mid-season starts with the next week that has not kicked off
  wk := coalesce((select min(week) from nfl_games where season = l.season and kickoff > now()), l.start_week);
  update leagues set phase = 'season', pick_deadline = null,
    start_week = greatest(start_week, wk),
    reg_end = greatest(reg_end, least(17, greatest(start_week, wk) + 1))
  where id = p_league;
  perform make_schedule(p_league);
end $$;

create or replace function start_draft(p_league uuid)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues; members uuid[]; total int; r int; i int; idx int;
begin
  select * into l from leagues where id = p_league;
  if l.commissioner is distinct from auth.uid() then raise exception 'Only the commissioner can start the draft'; end if;
  if l.phase <> 'setup' then raise exception 'The draft already started'; end if;
  select array_agg(user_id order by random()) into members from league_members where league_id = p_league;
  if coalesce(array_length(members,1),0) <> l.team_count then
    raise exception 'Need % owners to start (have %)', l.team_count, coalesce(array_length(members,1),0);
  end if;
  for i in 1..l.team_count loop
    update league_members set slot = i where league_id = p_league and user_id = members[i];
  end loop;
  delete from draft_picks where league_id = p_league;
  total := l.team_count * l.roster_size;
  for i in 1..total loop
    r := ((i-1) / l.team_count) + 1;
    idx := ((i-1) % l.team_count) + 1;
    if r % 2 = 0 then idx := l.team_count - idx + 1; end if;
    insert into draft_picks(league_id, pick_no, round, user_id) values (p_league, i, r, members[idx]);
  end loop;
  update leagues set phase = 'draft',
    pick_deadline = case when pick_seconds > 0 then now() + make_interval(secs => pick_seconds) end
  where id = p_league;
  perform run_autodraft(p_league);
end $$;

-- the actual pick; p_user is checked against the clock by the callers
create or replace function do_pick(p_league uuid, p_user uuid, p_player text, p_salary int, p_years int)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues; pk draft_picks; need int; left_after int;
begin
  select * into l from leagues where id = p_league for update;
  if l.phase <> 'draft' then raise exception 'The draft is not running'; end if;
  select * into pk from draft_picks where league_id = p_league and player_id is null order by pick_no limit 1;
  if pk.pick_no is null then raise exception 'The draft is over'; end if;
  if pk.user_id <> p_user then raise exception 'It is not your pick'; end if;
  if not exists(select 1 from player_asks where player_id = p_player) then raise exception 'Unknown player'; end if;
  if exists(select 1 from contracts where league_id = p_league and player_id = p_player) then raise exception 'He is already on a team'; end if;
  if p_years < 1 or p_years > 5 then raise exception 'Contract length must be 1 to 5 years'; end if;
  need := ask_price(l, p_player, p_years);
  if p_salary < need then raise exception 'He will not sign for less than $% over % years', need, p_years; end if;
  if p_salary > l.max_salary then raise exception 'The max salary is $%', l.max_salary; end if;
  left_after := l.roster_size - team_roster_count(p_league, p_user) - 1;
  if team_cap_used(p_league, p_user) + p_salary + l.min_salary * left_after > l.cap then
    raise exception 'That leaves too little cap to fill your roster. Keep $% per open spot.', l.min_salary;
  end if;
  update draft_picks set player_id = p_player where league_id = p_league and pick_no = pk.pick_no;
  insert into contracts(league_id, user_id, player_id, salary, years_left, acquired, signed_season)
  values (p_league, p_user, p_player, p_salary, p_years, 'draft', l.season);
  if not exists(select 1 from draft_picks where league_id = p_league and player_id is null) then
    perform finish_draft(p_league);
  else
    update leagues set pick_deadline = case when pick_seconds > 0 then now() + make_interval(secs => pick_seconds) end
    where id = p_league;
  end if;
end $$;

-- best affordable player, filling a sensible roster shape first
create or replace function autopick_player(p_league uuid, p_user uuid) returns text
language sql stable security definer set search_path = public as $$
  with have as (select p.pos, count(*) n from contracts c join players p on p.id = c.player_id
                where c.league_id = p_league and c.user_id = p_user group by p.pos),
  target(pos, n) as (values ('QB',3),('RB',8),('WR',9),('TE',3))
  select a.player_id
  from player_asks a join players p on p.id = a.player_id cross join leagues lg
  where lg.id = p_league
    and not exists(select 1 from contracts c where c.league_id = p_league and c.player_id = a.player_id)
    and ask_price(lg, a.player_id, 3) <= lg.cap - team_cap_used(p_league, p_user)
        - lg.min_salary * (lg.roster_size - team_roster_count(p_league, p_user) - 1)
  order by (coalesce((select h.n from have h where h.pos = p.pos),0) < (select t.n from target t where t.pos = p.pos)) desc,
           a.b3 desc, p.ppg desc nulls last
  limit 1;
$$;

create or replace function autopick_now(p_league uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare l leagues; pk draft_picks; pid text;
begin
  select * into l from leagues where id = p_league;
  select * into pk from draft_picks where league_id = p_league and player_id is null order by pick_no limit 1;
  if pk.pick_no is null then return false; end if;
  pid := autopick_player(p_league, pk.user_id);
  if pid is null then raise exception 'No affordable player left for the auto-pick'; end if;
  perform do_pick(p_league, pk.user_id, pid, ask_price(l, pid, 3), 3);
  return true;
end $$;

-- keep picking while the team on the clock has auto-draft on
create or replace function run_autodraft(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare i int := 0; on_clock uuid; ph text;
begin
  loop
    select phase into ph from leagues where id = p_league;
    exit when ph <> 'draft' or i > 500;
    select d.user_id into on_clock from draft_picks d where d.league_id = p_league and d.player_id is null order by pick_no limit 1;
    exit when on_clock is null;
    exit when not exists(select 1 from league_members where league_id = p_league and user_id = on_clock and autodraft);
    perform autopick_now(p_league);
    i := i + 1;
  end loop;
end $$;

create or replace function draft_pick_player(p_league uuid, p_player text, p_salary int, p_years int)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform do_pick(p_league, auth.uid(), p_player, p_salary, p_years);
  perform run_autodraft(p_league);
end $$;

-- anyone in the league can nudge the clock; it only picks once time is up
create or replace function draft_expire(p_league uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  if auth.uid() is not null and not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into l from leagues where id = p_league;
  if l.phase <> 'draft' or l.pick_deadline is null or l.pick_deadline > now() then return false; end if;
  perform autopick_now(p_league);
  perform run_autodraft(p_league);
  return true;
end $$;

create or replace function set_autodraft(p_league uuid, p_user uuid, p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  select * into l from leagues where id = p_league;
  if auth.uid() <> p_user and auth.uid() is distinct from l.commissioner then
    raise exception 'You can only change auto-draft for your own team';
  end if;
  update league_members set autodraft = p_on where league_id = p_league and user_id = p_user;
  perform run_autodraft(p_league);
end $$;

create or replace function draft_sweep() returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in select id from leagues where phase = 'draft' and pick_deadline is not null and pick_deadline <= now() loop
    begin perform draft_expire(r.id); exception when others then null; end;
  end loop;
end $$;
-- ===== v2 lineups, scoring, ESPN feed, standings, playoffs =====
create or replace function slot_ok(p_slot text, p_pos text) returns boolean language sql immutable as $$
  select case
    when p_slot = 'QB' then p_pos = 'QB'
    when p_slot like 'RB%' then p_pos = 'RB'
    when p_slot like 'WR%' then p_pos = 'WR'
    when p_slot = 'TE' then p_pos = 'TE'
    when p_slot like 'FLEX%' then p_pos in ('RB','WR','TE')
    when p_slot = 'SF' then p_pos in ('QB','RB','WR','TE')
    else false end;
$$;
create or replace function lineup_slots() returns text[] language sql immutable as $$
  select array['QB','RB1','RB2','WR1','WR2','TE','FLEX1','FLEX2','SF'];
$$;

-- fantasy points: 1 per catch (1.5 for tight ends)
create or replace function fpts(s jsonb, p_pos text) returns numeric language sql immutable as $$
  select round(
      coalesce((s->>'pass_yds')::numeric,0) * .04 + coalesce((s->>'pass_td')::numeric,0) * 4
    - coalesce((s->>'int')::numeric,0) * 2
    + coalesce((s->>'rush_yds')::numeric,0) * .1 + coalesce((s->>'rush_td')::numeric,0) * 6
    + coalesce((s->>'rec')::numeric,0) * (case when p_pos = 'TE' then 1.5 else 1 end)
    + coalesce((s->>'rec_yds')::numeric,0) * .1 + coalesce((s->>'rec_td')::numeric,0) * 6
    - coalesce((s->>'fum_lost')::numeric,0) * 2 + coalesce((s->>'ret_td')::numeric,0) * 6, 2);
$$;

-- best lineup by season scoring average, skipping IR and bye weeks
create or replace function auto_lineup(p_league uuid, p_user uuid, p_season int, p_week int)
returns table(slot text, player_id text) language plpgsql stable security definer set search_path = public as $$
declare s text; used text[] := '{}'; pick text; has_games boolean;
begin
  has_games := exists(select 1 from nfl_games g where g.season = p_season and g.week = p_week);
  foreach s in array lineup_slots() loop
    select c.player_id into pick
    from contracts c join players p on p.id = c.player_id
    where c.league_id = p_league and c.user_id = p_user and slot_ok(s, p.pos)
      and not (c.player_id = any(used)) and coalesce(p.status,'ACT') <> 'RES'
      and (not has_games or exists(select 1 from nfl_games g where g.season = p_season and g.week = p_week and (g.home = p.nfl_team or g.away = p.nfl_team)))
    order by coalesce(nullif(p.ppg,0), p.ppg_prev, 0) desc
    limit 1;
    if pick is not null then used := used || pick; end if;
    slot := s; player_id := pick; return next; pick := null;
  end loop;
end $$;

create or replace function get_lineup(p_league uuid, p_user uuid, p_season int, p_week int)
returns table(slot text, player_id text) language sql stable security definer set search_path = public as $$
  select s.slot, lu.player_id from unnest(lineup_slots()) with ordinality s(slot, o)
    left join lineups lu on lu.league_id = p_league and lu.user_id = p_user and lu.season = p_season and lu.week = p_week and lu.slot = s.slot
  where exists(select 1 from lineups x where x.league_id = p_league and x.user_id = p_user and x.season = p_season and x.week = p_week)
  union all
  select a.slot, a.player_id from auto_lineup(p_league, p_user, p_season, p_week) a
  where not exists(select 1 from lineups x where x.league_id = p_league and x.user_id = p_user and x.season = p_season and x.week = p_week);
$$;

create or replace function set_lineup(p_league uuid, p_week int, p_slots jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues; s text; nw text; od text; cur jsonb; seen text[] := '{}'; ppos text; pname text;
begin
  select * into l from leagues where id = p_league;
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  if l.phase = 'setup' or l.phase = 'draft' then raise exception 'Lineups open after the draft'; end if;
  if not exists(select 1 from matchups m where m.league_id = p_league and m.season = l.season and m.week = p_week
                and auth.uid() in (m.home, m.away)) then raise exception 'You have no game in week %', p_week; end if;
  select coalesce(jsonb_object_agg(g.slot, g.player_id), '{}') into cur from get_lineup(p_league, auth.uid(), l.season, p_week) g;
  foreach s in array lineup_slots() loop
    nw := nullif(p_slots->>s, '');
    od := cur->>s;
    if nw is not null then
      if nw = any(seen) then raise exception 'A player can only fill one slot'; end if;
      seen := seen || nw;
    end if;
    continue when nw is not distinct from od;
    if od is not null and player_locked(od, l.season, p_week) then
      select name into pname from players where id = od;
      raise exception '%''s game has started, so he stays in his slot', pname;
    end if;
    if nw is not null then
      select p.pos, p.name into ppos, pname from players p where p.id = nw;
      if not exists(select 1 from contracts where league_id = p_league and user_id = auth.uid() and player_id = nw) then
        raise exception '% is not on your roster', coalesce(pname, 'That player');
      end if;
      if not slot_ok(s, ppos) then raise exception '% (%) cannot play %', pname, ppos, s; end if;
      if player_locked(nw, l.season, p_week) and not exists(select 1 from jsonb_each_text(cur) e where e.value = nw) then
        raise exception '%''s game has started', pname;
      end if;
    end if;
  end loop;
  delete from lineups where league_id = p_league and user_id = auth.uid() and season = l.season and week = p_week;
  insert into lineups(league_id, user_id, season, week, slot, player_id)
  select p_league, auth.uid(), l.season, p_week, s2, nullif(p_slots->>s2, '') from unnest(lineup_slots()) s2;
end $$;

-- freeze auto lineups once a week kicks off, so nobody's lineup shifts mid-week
create or replace function materialize_lineups(p_season int, p_week int) returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  if not exists(select 1 from nfl_games where season = p_season and week = p_week and kickoff <= now()) then return; end if;
  for r in select m.league_id, u.uid from matchups m cross join lateral (values (m.home), (m.away)) u(uid)
           where m.season = p_season and m.week = p_week
             and not exists(select 1 from lineups x where x.league_id = m.league_id and x.user_id = u.uid and x.season = p_season and x.week = p_week) loop
    insert into lineups(league_id, user_id, season, week, slot, player_id)
    select r.league_id, r.uid, p_season, p_week, a.slot, a.player_id from auto_lineup(r.league_id, r.uid, p_season, p_week) a
    on conflict do nothing;
  end loop;
end $$;

create or replace function team_week_points(p_league uuid, p_user uuid, p_season int, p_week int) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(s.pts), 0) from get_lineup(p_league, p_user, p_season, p_week) g
    join player_week_stats s on s.player_id = g.player_id and s.season = p_season and s.week = p_week;
$$;

create or replace function update_scores(p_season int, p_week int) returns void
language sql security definer set search_path = public as $$
  update matchups m set home_pts = team_week_points(m.league_id, m.home, m.season, m.week),
                        away_pts = team_week_points(m.league_id, m.away, m.season, m.week)
  where m.season = p_season and m.week = p_week;
$$;

create or replace function league_standings(p_league uuid)
returns table(user_id uuid, w int, l int, t int, pf numeric, pa numeric) language sql stable security definer set search_path = public as $$
  with lg as (select * from leagues where id = p_league),
  g as (select m.home u, m.home_pts f, m.away_pts a from matchups m, lg where m.league_id = p_league and m.season = lg.season and m.kind = 'reg' and week_final(m.season, m.week)
        union all
        select m.away, m.away_pts, m.home_pts from matchups m, lg where m.league_id = p_league and m.season = lg.season and m.kind = 'reg' and week_final(m.season, m.week))
  select mem.user_id,
    count(*) filter (where g.f > g.a)::int, count(*) filter (where g.f < g.a)::int, count(*) filter (where g.f = g.a)::int,
    coalesce(sum(g.f),0), coalesce(sum(g.a),0)
  from league_members mem left join g on g.u = mem.user_id
  where mem.league_id = p_league
  group by mem.user_id
  order by 2 desc, 4 desc, 5 desc;
$$;

-- top four make the playoffs after a week-14 regular season: semis week 15, final week 16
create or replace function check_playoffs(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues; seeds uuid[]; m1 matchups; m2 matchups; w1 uuid; w2 uuid; l1 uuid; l2 uuid; f matchups;
begin
  select * into l from leagues where id = p_league;
  if l.phase <> 'season' or l.champion is not null then return; end if;
  if not week_final(l.season, l.reg_end) then return; end if;
  select array_agg(s.user_id) into seeds from league_standings(p_league) s;
  if l.reg_end >= 16 then
    update leagues set champion = seeds[1] where id = p_league; return;
  end if;
  if not exists(select 1 from matchups where league_id = p_league and season = l.season and kind = 'semi') then
    insert into matchups(league_id, season, week, home, away, kind) values
      (p_league, l.season, l.reg_end + 1, seeds[1], seeds[4], 'semi'),
      (p_league, l.season, l.reg_end + 1, seeds[2], seeds[3], 'semi');
    return;
  end if;
  if not week_final(l.season, l.reg_end + 1) then return; end if;
  if not exists(select 1 from matchups where league_id = p_league and season = l.season and kind = 'final') then
    select * into m1 from matchups where league_id = p_league and season = l.season and kind = 'semi' and home = seeds[1];
    select * into m2 from matchups where league_id = p_league and season = l.season and kind = 'semi' and home = seeds[2];
    w1 := case when m1.away_pts > m1.home_pts then m1.away else m1.home end;  l1 := case when w1 = m1.home then m1.away else m1.home end;
    w2 := case when m2.away_pts > m2.home_pts then m2.away else m2.home end;  l2 := case when w2 = m2.home then m2.away else m2.home end;
    insert into matchups(league_id, season, week, home, away, kind) values
      (p_league, l.season, l.reg_end + 2, w1, w2, 'final'), (p_league, l.season, l.reg_end + 2, l1, l2, 'third');
    return;
  end if;
  if not week_final(l.season, l.reg_end + 2) then return; end if;
  select * into f from matchups where league_id = p_league and season = l.season and kind = 'final';
  update leagues set champion = case when f.away_pts > f.home_pts then f.away else f.home end where id = p_league;
end $$;

-- ---------- ESPN feed (unofficial public JSON, pulled from inside the database) ----------
create or replace function espn_season() returns int language sql stable as $$
  select (extract(year from now()) - case when extract(month from now()) < 3 then 1 else 0 end)::int;
$$;
create or replace function espn_get(p_kind text, p_ref text, p_url text) returns void
language plpgsql security definer set search_path = public, net as $$
declare rid bigint;
begin
  rid := net.http_get(url := p_url, timeout_milliseconds := 15000);
  insert into espn_requests(id, kind, ref) values (rid, p_kind, p_ref) on conflict do nothing;
end $$;

create or replace function espn_take_board(js jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare e jsonb; wk int; yr int; st int; h jsonb; a jsonb;
begin
  yr := (js->'season'->>'year')::int; st := (js->'season'->>'type')::int; wk := (js->'week'->>'number')::int;
  if st is distinct from 2 or wk is null then return; end if;
  for e in select * from jsonb_array_elements(js->'events') loop
    select c into h from jsonb_array_elements(e->'competitions'->0->'competitors') c where c->>'homeAway' = 'home';
    select c into a from jsonb_array_elements(e->'competitions'->0->'competitors') c where c->>'homeAway' = 'away';
    insert into nfl_games(event_id, season, week, home, away, kickoff, state, completed, home_score, away_score)
    values (e->>'id', yr, wk, espn_team(h->'team'->>'abbreviation'), espn_team(a->'team'->>'abbreviation'), (e->>'date')::timestamptz,
            e->'status'->'type'->>'state', (e->'status'->'type'->>'completed')::boolean,
            nullif(h->>'score','')::int, nullif(a->>'score','')::int)
    on conflict (event_id) do update set kickoff = excluded.kickoff, state = excluded.state, completed = excluded.completed,
      home_score = excluded.home_score, away_score = excluded.away_score, week = excluded.week, season = excluded.season,
      home = excluded.home, away = excluded.away;
  end loop;
end $$;

create or replace function espn_take_summary(p_event text, js jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare g nfl_games; r record; pid text; done boolean;
begin
  select * into g from nfl_games where event_id = p_event;
  if g.event_id is null then return; end if;
  for r in
    with cat as (
      select t->'team'->>'abbreviation' tm, c->>'name' cn, c->'keys' ks, a
      from jsonb_array_elements(js->'boxscore'->'players') t, jsonb_array_elements(t->'statistics') c, jsonb_array_elements(c->'athletes') a
      where c->>'name' in ('passing','rushing','receiving','fumbles','kickReturns','puntReturns')),
    kv as (
      select tm, a->'athlete'->>'id' eid, a->'athlete'->>'displayName' nm, cn, ks->>(i::int - 1) k,
             nullif(regexp_replace(v, '[^0-9.-]', '', 'g'), '')::numeric val
      from cat, jsonb_array_elements_text(a->'stats') with ordinality x(v, i)
      where ks->>(i::int - 1) in ('passingYards','passingTouchdowns','interceptions','rushingYards','rushingTouchdowns',
                                  'receptions','receivingYards','receivingTouchdowns','fumblesLost','kickReturnTouchdowns','puntReturnTouchdowns'))
    select eid, max(nm) nm, max(tm) tm, bool_or(cn in ('passing','rushing','receiving')) skill,
      jsonb_strip_nulls(jsonb_build_object(
        'pass_yds', sum(val) filter (where cn='passing' and k='passingYards'),
        'pass_td',  sum(val) filter (where cn='passing' and k='passingTouchdowns'),
        'int',      sum(val) filter (where cn='passing' and k='interceptions'),
        'rush_yds', sum(val) filter (where k='rushingYards'),
        'rush_td',  sum(val) filter (where k='rushingTouchdowns'),
        'rec',      sum(val) filter (where k='receptions'),
        'rec_yds',  sum(val) filter (where k='receivingYards'),
        'rec_td',   sum(val) filter (where k='receivingTouchdowns'),
        'fum_lost', sum(val) filter (where k='fumblesLost'),
        'ret_td',   sum(val) filter (where k in ('kickReturnTouchdowns','puntReturnTouchdowns')))) stats
    from kv group by eid
  loop
    continue when not r.skill;
    select id into pid from players where espn_id = r.eid;
    if pid is null then
      select min(id) into pid from players where norm_name(name) = norm_name(r.nm) and nfl_team = espn_team(r.tm) and espn_id is null
        having count(*) = 1;
      if pid is null then
        select min(id) into pid from players where norm_name(name) = norm_name(r.nm) and espn_id is null having count(*) = 1;
      end if;
      if pid is not null then update players set espn_id = r.eid where id = pid;
      else insert into espn_unmatched(espn_id, name, team) values (r.eid, r.nm, r.tm) on conflict do nothing; end if;
    end if;
    continue when pid is null;
    insert into player_week_stats(season, week, player_id, pts, stats, event_id)
    values (g.season, g.week, pid, fpts(r.stats, (select pos from players where id = pid)), r.stats, p_event)
    on conflict (season, week, player_id) do update set pts = excluded.pts, stats = excluded.stats, event_id = excluded.event_id;
  end loop;
  done := coalesce((js->'header'->'competitions'->0->'status'->'type'->>'completed')::boolean, false);
  update nfl_games set pulled_at = now(), finalized = (finalized or done) where event_id = p_event;
end $$;

create or replace function espn_tick() returns void
language plpgsql security definer set search_path = public, net as $$
declare r record; yr int := espn_season(); w int; touched int[] := '{}'; js jsonb; g record; i int;
begin
  -- 1) read finished responses
  for r in select q.id, q.kind, q.ref, h.status_code, h.content from espn_requests q join net._http_response h on h.id = q.id loop
    begin
      if r.status_code = 200 then
        js := r.content::jsonb;
        if r.kind = 'board' then perform espn_take_board(js);
        elsif r.kind = 'sum' then
          perform espn_take_summary(r.ref, js);
          select week into w from nfl_games where event_id = r.ref;
          touched := touched || w;
        end if;
      end if;
    exception when others then null;
    end;
    delete from espn_requests where id = r.id;
  end loop;
  delete from espn_requests where created < now() - interval '10 minutes';

  -- 2) ask for fresh data: this week's scoreboard, the full schedule when missing, box scores for live/just-finished games
  perform espn_get('board', null, 'https://site.api.espn.com/apis/site/v2/sports/football/nfl/scoreboard');
  if (select count(*) from nfl_games where season = yr) < 272
     and not exists(select 1 from espn_requests where kind = 'board' and ref = 'sched') then
    for i in 1..18 loop
      perform espn_get('board', 'sched', format('https://site.api.espn.com/apis/site/v2/sports/football/nfl/scoreboard?dates=%s&seasontype=2&week=%s', yr, i));
    end loop;
  end if;
  for g in select event_id from nfl_games
           where season = yr and not finalized and kickoff <= now()
             and (pulled_at is null or pulled_at < now() - interval '50 seconds')
           order by kickoff limit 20 loop
    if not exists(select 1 from espn_requests where kind = 'sum' and ref = g.event_id) then
      perform espn_get('sum', g.event_id, 'https://site.api.espn.com/apis/site/v2/sports/football/nfl/summary?event=' || g.event_id);
    end if;
  end loop;

  -- 3) lineups, scores, playoffs
  w := nfl_current_week(yr);
  perform materialize_lineups(yr, w);
  touched := touched || w;
  for w in select distinct unnest(touched) loop
    if w is not null then perform update_scores(yr, w); end if;
  end loop;
  for r in select id from leagues where phase = 'season' and season = yr and champion is null loop
    perform check_playoffs(r.id);
  end loop;
end $$;
-- ===== v2 trades, phases, read helpers, permissions =====
create or replace function trade_check(p_league uuid, a uuid, b uuid, a_gives text[], b_gives text[]) returns void
language plpgsql stable security definer set search_path = public as $$
declare l leagues; a_out int; a_in int; b_out int; b_in int; nm text;
begin
  select * into l from leagues where id = p_league;
  if l.phase not in ('season','fa') then raise exception 'Trades open after the draft'; end if;
  select name into nm from players p where p.id = any(a_gives)
    and not exists(select 1 from contracts c where c.league_id = p_league and c.user_id = a and c.player_id = p.id) limit 1;
  if nm is not null then raise exception '% is no longer on that roster', nm; end if;
  select name into nm from players p where p.id = any(b_gives)
    and not exists(select 1 from contracts c where c.league_id = p_league and c.user_id = b and c.player_id = p.id) limit 1;
  if nm is not null then raise exception '% is no longer on that roster', nm; end if;
  select coalesce(sum(salary),0) into a_out from contracts where league_id = p_league and player_id = any(a_gives);
  select coalesce(sum(salary),0) into b_out from contracts where league_id = p_league and player_id = any(b_gives);
  if team_cap_used(p_league, a) - a_out + b_out > l.cap then raise exception 'The trade puts % over the cap', (select team_name from league_members where league_id=p_league and user_id=a); end if;
  if team_cap_used(p_league, b) - b_out + a_out > l.cap then raise exception 'The trade puts % over the cap', (select team_name from league_members where league_id=p_league and user_id=b); end if;
  if team_roster_count(p_league, a) - coalesce(array_length(a_gives,1),0) + coalesce(array_length(b_gives,1),0) > l.roster_size
    or team_roster_count(p_league, b) - coalesce(array_length(b_gives,1),0) + coalesce(array_length(a_gives,1),0) > l.roster_size then
    raise exception 'The trade leaves a roster over % players', l.roster_size;
  end if;
end $$;

create or replace function propose_trade(p_league uuid, p_to uuid, p_give text[], p_get text[], p_note text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare tid uuid;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  if p_to = auth.uid() or not exists(select 1 from league_members where league_id = p_league and user_id = p_to) then
    raise exception 'Pick another team to trade with';
  end if;
  if coalesce(array_length(p_give,1),0) + coalesce(array_length(p_get,1),0) = 0 then raise exception 'Add at least one player'; end if;
  perform trade_check(p_league, auth.uid(), p_to, coalesce(p_give,'{}'), coalesce(p_get,'{}'));
  insert into trades(league_id, proposer, receiver, give_players, get_players, note)
  values (p_league, auth.uid(), p_to, coalesce(p_give,'{}'), coalesce(p_get,'{}'), left(p_note, 280)) returning id into tid;
  return tid;
end $$;

create or replace function respond_trade(p_trade uuid, p_accept boolean)
returns void language plpgsql security definer set search_path = public as $$
declare t trades; pid text;
begin
  select * into t from trades where id = p_trade for update;
  if t.id is null or t.status <> 'pending' then raise exception 'That trade is no longer open'; end if;
  if t.receiver <> auth.uid() then raise exception 'Only the other team can answer this trade'; end if;
  if not p_accept then update trades set status = 'rejected' where id = p_trade; return; end if;
  perform trade_check(t.league_id, t.proposer, t.receiver, t.give_players, t.get_players);
  update contracts set user_id = t.receiver, acquired = 'trade' where league_id = t.league_id and player_id = any(t.give_players);
  update contracts set user_id = t.proposer, acquired = 'trade' where league_id = t.league_id and player_id = any(t.get_players);
  update trades set status = 'accepted' where id = p_trade;
  foreach pid in array t.give_players || t.get_players loop
    perform cancel_trades_with(t.league_id, pid);
    perform clear_unlocked_lineups(t.league_id, pid);
  end loop;
end $$;

create or replace function cancel_trade(p_trade uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update trades set status = 'cancelled' where id = p_trade and proposer = auth.uid() and status = 'pending';
  if not found then raise exception 'You can only cancel your own open offers'; end if;
end $$;

-- season -> free agency -> next season (extensions and tags kick in, expired deals come off)
create or replace function advance_phase(p_league uuid)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  select * into l from leagues where id = p_league;
  if l.commissioner is distinct from auth.uid() then raise exception 'Only the commissioner can advance the league'; end if;
  if l.phase = 'season' then
    update leagues set phase = 'fa' where id = p_league;
    update trades set status = 'cancelled' where league_id = p_league and status = 'pending';
  elsif l.phase = 'fa' then
    update contracts set years_left = years_left - 1 where league_id = p_league;
    update contracts set salary = next_salary, years_left = next_years,
      acquired = case when next_tag then 'tag' else 'extension' end, signed_season = l.season + 1
    where league_id = p_league and next_years is not null;
    update contracts set next_salary = null, next_years = null, next_tag = false where league_id = p_league;
    delete from contracts where league_id = p_league and years_left <= 0;
    update dead_money set years_left = years_left - 1 where league_id = p_league;
    delete from dead_money where league_id = p_league and years_left <= 0;
    update trades set status = 'cancelled' where league_id = p_league and status = 'pending';
    update leagues set phase = 'season', season = season + 1, start_week = 1, reg_end = 14, champion = null where id = p_league;
    perform make_schedule(p_league);
  else
    raise exception 'The league moves to the season when the draft ends';
  end if;
end $$;

create or replace function league_snapshot(p_league uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l leagues;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into l from leagues where id = p_league;
  return jsonb_build_object(
    'now', now(),
    'league', to_jsonb(l) || jsonb_build_object('week', least(greatest(nfl_current_week(l.season), l.start_week), l.reg_end + 2)),
    'members', coalesce((select jsonb_agg(jsonb_build_object('user_id',m.user_id,'team',m.team_name,'slot',m.slot,'name',p.display_name,
        'autodraft',m.autodraft,'tag_used',m.tag_season = l.season,
        'cap_used',team_cap_used(p_league,m.user_id),'roster',team_roster_count(p_league,m.user_id)) order by m.slot nulls last, m.team_name)
      from league_members m join profiles p on p.id = m.user_id where m.league_id = p_league), '[]'),
    'contracts', coalesce((select jsonb_agg(jsonb_build_object('player_id',c.player_id,'user_id',c.user_id,'salary',c.salary,'years_left',c.years_left,
        'acquired',c.acquired,'next_salary',c.next_salary,'next_years',c.next_years,'next_tag',c.next_tag)) from contracts c where c.league_id = p_league), '[]'),
    'dead', coalesce((select jsonb_agg(to_jsonb(d)) from dead_money d where d.league_id = p_league), '[]'),
    'picks', case when l.phase = 'draft' then coalesce((select jsonb_agg(jsonb_build_object('pick_no',k.pick_no,'round',k.round,'user_id',k.user_id,'player_id',k.player_id) order by k.pick_no)
        from draft_picks k where k.league_id = p_league), '[]') else '[]' end,
    'standings', coalesce((select jsonb_agg(to_jsonb(s)) from league_standings(p_league) s), '[]'),
    'trades', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from trades t where t.league_id = p_league
        and (t.proposer = auth.uid() or t.receiver = auth.uid() or t.status = 'accepted') and t.created_at > now() - interval '60 days'), '[]'));
end $$;

create or replace function week_view(p_league uuid, p_week int)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l leagues;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into l from leagues where id = p_league;
  return jsonb_build_object(
    'week', p_week,
    'final', week_final(l.season, p_week),
    'matchups', coalesce((select jsonb_agg(jsonb_build_object('home',m.home,'away',m.away,'home_pts',team_week_points(p_league,m.home,l.season,p_week),
        'away_pts',team_week_points(p_league,m.away,l.season,p_week),'kind',m.kind)) from matchups m
      where m.league_id = p_league and m.season = l.season and m.week = p_week), '[]'),
    'lineups', coalesce((select jsonb_object_agg(u.uid, (select jsonb_agg(jsonb_build_object('slot',g.slot,'player_id',g.player_id,
        'pts',(select s.pts from player_week_stats s where s.season=l.season and s.week=p_week and s.player_id=g.player_id),
        'stats',(select s.stats from player_week_stats s where s.season=l.season and s.week=p_week and s.player_id=g.player_id),
        'locked',case when g.player_id is null then false else player_locked(g.player_id, l.season, p_week) end))
        from get_lineup(p_league, u.uid, l.season, p_week) g))
      from (select distinct x.uid from matchups m cross join lateral (values (m.home),(m.away)) x(uid)
            where m.league_id = p_league and m.season = l.season and m.week = p_week) u), '{}'),
    'saved', exists(select 1 from lineups where league_id = p_league and user_id = auth.uid() and season = l.season and week = p_week),
    'games', coalesce((select jsonb_agg(to_jsonb(g) order by g.kickoff) from nfl_games g where g.season = l.season and g.week = p_week), '[]'),
    'mystats', coalesce((select jsonb_object_agg(s.player_id, s.pts) from player_week_stats s join contracts c on c.player_id = s.player_id
        and c.league_id = p_league and c.user_id = auth.uid() where s.season = l.season and s.week = p_week), '{}'));
end $$;

-- ---------- permissions: owners call only the front-door functions ----------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prokind = 'f' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
grant execute on function
  create_league(text,text,int,int,int), join_league(text,text), rename_team(uuid,text), league_settings(uuid,int,int),
  start_draft(uuid), draft_pick_player(uuid,text,int,int), draft_expire(uuid), set_autodraft(uuid,uuid,boolean),
  make_offer(uuid,text,int,int), take_counter(uuid,text,int), use_tag(uuid,text), release_player(uuid,text),
  set_lineup(uuid,int,jsonb), propose_trade(uuid,uuid,text[],text[],text), respond_trade(uuid,boolean), cancel_trade(uuid),
  advance_phase(uuid), league_snapshot(uuid), week_view(uuid,int)
to authenticated;
-- RLS policies call is_member as the signed-in user
grant execute on function is_member(uuid) to authenticated;
insert into player_asks(player_id,b1,b2,b3,b4,b5,flex) values
('jaxon-smith-njigba-wr',246,246,246,246,246,0.9194),
('jahmyr-gibbs-rb',246,246,246,246,246,0.9338),
('ceedee-lamb-wr',242,245,245,245,245,0.9024),
('ja-marr-chase-wr',234,238,243,243,243,0.9291),
('kenneth-walker-iii-rb',243,243,243,243,243,0.9371),
('bijan-robinson-rb',230,235,240,241,241,0.9344),
('brock-bowers-te',228,237,240,240,240,0.902),
('josh-allen-qb',230,235,239,242,242,0.9322),
('trey-mcbride-te',232,237,239,239,239,0.905),
('joe-burrow-qb',230,235,237,238,238,0.9017),
('amon-ra-st-brown-wr',228,233,233,234,235,0.9047),
('brock-purdy-qb',207,211,216,221,222,0.921),
('puka-nacua-wr',208,208,208,208,208,0.9135),
('chuba-hubbard-rb',203,200,198,196,195,0.9119),
('isaiah-likely-te',188,191,196,201,202,0.9118),
('tee-higgins-wr',192,195,195,196,198,0.9084),
('christian-watson-wr',182,185,185,186,187,0.8916),
('bucky-irving-rb',176,179,183,184,185,0.9115),
('dak-prescott-qb',182,180,180,181,182,0.9064),
('george-pickens-wr',174,176,180,186,187,0.898),
('james-cook-rb',184,180,178,176,175,0.9039),
('javonte-williams-rb',173,171,171,172,173,0.8974),
('patrick-mahomes-qb',162,165,169,170,171,0.8898),
('chris-olave-wr',161,164,168,169,170,0.8899),
('c-j-stroud-qb',153,159,166,173,176,0.915),
('kyren-williams-rb',152,151,151,152,153,0.8806),
('nico-collins-wr',147,149,149,150,151,0.907),
('ashton-jeanty-rb',137,143,149,155,158,0.8898),
('matthew-golden-wr',133,138,144,150,153,0.8998),
('trevor-lawrence-qb',130,132,135,139,140,0.8924),
('zay-flowers-wr',128,130,133,134,135,0.8871),
('parker-washington-wr',122,127,132,138,140,0.8841),
('d-andre-swift-rb',136,133,131,130,129,0.8878),
('jared-goff-qb',128,130,130,130,131,0.8852),
('jonathan-taylor-rb',133,130,128,127,126,0.8735),
('drake-maye-qb',117,122,127,131,134,0.9009),
('christian-mccaffrey-rb',129,127,125,124,123,0.8708),
('bhayshul-tuten-rb',119,121,124,125,126,0.8738),
('jordan-love-qb',118,120,123,127,128,0.8863),
('tetairoa-mcmillan-wr',111,116,120,125,127,0.8952),
('jayden-daniels-qb',104,108,113,117,120,0.8735),
('de-von-achane-rb',109,111,111,112,112,0.879),
('malik-nabers-wr',102,106,111,115,118,0.9026),
('harold-fannin-jr-te',95,98,102,106,108,0.8961),
('drake-london-wr',97,99,101,104,104,0.8986),
('chase-brown-rb',97,96,96,96,97,0.8666),
('caleb-williams-qb',88,92,95,99,101,0.8756),
('jaylen-warren-rb',96,94,93,92,91,0.8967),
('george-kittle-te',95,94,92,92,91,0.8745),
('luther-burden-iii-wr',83,86,90,94,96,0.8916),
('justin-jefferson-wr',88,89,89,90,90,0.8958),
('bryce-young-qb',80,83,86,90,92,0.893),
('tyler-shough-qb',80,82,84,86,87,0.8606),
('jameson-williams-wr',80,81,83,86,86,0.8883),
('michael-wilson-wr',79,80,82,83,83,0.8597),
('breece-hall-rb',79,81,81,81,82,0.893),
('rashee-rice-wr',75,76,78,79,79,0.8975),
('jalen-hurts-qb',73,74,76,78,79,0.8698),
('cam-skattebo-rb',74,75,76,77,77,0.8726),
('garrett-wilson-wr',72,73,75,76,76,0.8712),
('devonta-smith-wr',74,74,74,74,74,0.8758),
('josh-jacobs-rb',72,71,70,69,68,0.8876),
('tony-pollard-rb',70,68,67,67,66,0.8657),
('t-j-hockenson-te',66,65,65,66,66,0.8644),
('sam-laporta-te',61,63,65,67,69,0.8624),
('davante-adams-wr',65,64,63,63,62,0.8787),
('blake-corum-rb',62,62,62,62,62,0.8805),
('tyler-warren-te',54,56,58,60,61,0.8735),
('jaxson-dart-qb',52,54,57,59,60,0.8785),
('derrick-henry-rb',55,54,54,53,53,0.8698),
('lamar-jackson-qb',50,51,52,53,54,0.8541),
('dj-moore-wr',53,52,52,51,51,0.8821),
('dalton-kincaid-te',50,51,52,52,53,0.8685),
('quinshon-judkins-rb',47,49,51,53,54,0.8598),
('travis-kelce-te',50,50,49,49,48,0.879),
('mike-evans-wr',48,47,47,46,46,0.8853),
('kirk-cousins-qb',48,47,46,46,46,0.8542),
('deshaun-watson-qb',44,44,45,45,46,0.8848),
('stefon-diggs-wr',46,45,44,44,43,0.8598),
('deebo-samuel-sr-wr',46,45,44,44,43,0.8566),
('emmett-johnson-rb',41,42,44,45,46,0.8774),
('colston-loveland-te',37,39,40,41,42,0.8544),
('dallas-goedert-te',38,37,37,36,36,0.8685),
('pat-freiermuth-te',33,34,34,34,34,0.8866),
('tucker-kraft-te',32,31,32,32,32,0.8657),
('bo-nix-qb',31,31,31,32,32,0.8674),
('ollie-gordon-ii-rb',29,30,31,33,33,0.8566),
('matthew-stafford-qb',31,30,30,30,29,0.8868),
('rhamondre-stevenson-rb',31,31,30,30,29,0.8692),
('mike-gesicki-te',29,29,29,28,28,0.8666),
('rj-harvey-rb',26,26,26,27,27,0.8546),
('travis-etienne-rb',23,23,23,22,22,0.8543),
('cam-ward-qb',19,19,20,21,21,0.85),
('drew-lock-qb',18,19,19,20,20,0.8774),
('braelon-allen-rb',17,17,18,19,19,0.8623),
('tre-tucker-wr',16,17,17,17,17,0.8521),
('devaughn-vele-wr',17,17,17,17,18,0.85),
('jacoby-brissett-qb',15,15,15,15,15,0.85),
('omarion-hampton-rb',15,15,15,15,16,0.8548),
('geno-smith-qb',15,15,14,14,14,0.8686),
('jalen-coker-wr',14,14,14,15,15,0.855),
('kyle-pitts-te',13,13,13,13,13,0.8747),
('jake-tonges-te',12,13,13,13,13,0.8807),
('brenton-strange-te',12,12,13,13,13,0.8631),
('alec-pierce-wr',12,12,12,12,12,0.8705),
('kyle-monangai-rb',11,11,12,12,12,0.8585),
('denzel-boston-wr',11,12,12,12,13,0.8673),
('dalton-schultz-te',12,12,11,11,11,0.8578),
('justin-herbert-qb',11,11,11,11,11,0.877),
('hunter-henry-te',10,10,10,10,9,0.8788),
('a-j-brown-wr',10,10,10,10,10,0.8736),
('juwan-johnson-te',11,11,10,10,10,0.8528),
('michael-mayer-te',9,9,9,9,9,0.861),
('michael-penix-jr-qb',8,8,8,8,8,0.8795),
('ryan-flournoy-wr',7,7,7,7,7,0.8789),
('ladd-mcconkey-wr',7,7,7,7,7,0.8737),
('rome-odunze-wr',7,7,7,7,7,0.8625),
('aaron-jones-rb',7,6,6,6,6,0.8778),
('alvin-kamara-rb',6,6,6,6,6,0.851),
('mark-andrews-te',6,6,6,6,6,0.8606),
('sam-darnold-qb',6,6,6,6,6,0.85),
('tommy-tremble-te',6,6,6,6,6,0.85),
('tyler-allgeier-rb',6,6,6,6,6,0.8514),
('chig-okonkwo-te',6,6,6,6,6,0.8802),
('malik-willis-qb',6,6,6,6,6,0.85),
('aj-barner-te',5,6,6,6,6,0.8634),
('jameis-winston-qb',5,5,5,5,5,0.872),
('darren-waller-te',5,5,5,5,5,0.874),
('kyler-murray-qb',5,5,5,5,5,0.858),
('khalil-shakir-wr',5,5,5,5,5,0.85),
('darnell-washington-te',5,5,5,5,5,0.8784),
('demario-douglas-wr',5,5,5,5,5,0.8696),
('josh-downs-wr',6,5,5,6,6,0.8776),
('woody-marks-rb',5,5,5,5,5,0.8752),
('mason-taylor-te',5,5,5,5,5,0.8784),
('tyler-higbee-te',4,4,4,4,4,0.8562),
('saquon-barkley-rb',4,4,4,4,4,0.85),
('baker-mayfield-qb',4,4,4,4,4,0.85),
('greg-dulcich-te',4,4,4,4,4,0.859),
('rachaad-white-rb',4,4,4,4,4,0.8674),
('jake-ferguson-te',4,4,4,4,4,0.8614),
('wan-dale-robinson-wr',4,4,4,4,4,0.85),
('emanuel-wilson-rb',4,4,4,4,4,0.85),
('j-j-mccarthy-qb',4,4,4,4,4,0.855),
('emeka-egbuka-wr',4,4,4,5,5,0.8794),
('kenyon-sadiq-te',4,4,4,4,4,0.873),
('keenan-allen-wr',3,3,3,3,3,0.8763),
('evan-engram-te',3,3,3,3,3,0.85),
('justice-hill-rb',4,3,3,3,3,0.8599),
('dk-metcalf-wr',3,3,3,3,4,0.8591),
('tyler-huntley-qb',3,3,3,3,3,0.8551),
('kenny-gainwell-rb',4,3,3,3,3,0.8583),
('cade-otton-te',3,3,3,3,3,0.8767),
('zach-charbonnet-rb',3,3,3,3,3,0.8619),
('gunnar-helm-te',3,3,3,3,3,0.85),
('eli-raridon-te',3,3,3,3,3,0.85),
('terry-mclaurin-wr',2,2,2,2,2,0.8753),
('michael-pittman-wr',2,2,2,2,2,0.8661),
('jacory-croskey-merritt-rb',2,2,2,2,2,0.8541),
('joe-flacco-qb',1,1,1,1,1,0.85),
('josh-johnson-qb',1,1,1,1,1,0.8694),
('andy-dalton-qb',1,1,1,1,1,0.8546),
('tyrod-taylor-qb',1,1,1,1,1,0.8518),
('case-keenum-qb',1,1,1,1,1,0.85),
('kyle-juszczyk-rb',1,1,1,1,1,0.85),
('zach-ertz-te',1,1,1,1,1,0.85),
('chris-manhertz-te',1,1,1,1,1,0.8686),
('michael-burton-rb',1,1,1,1,1,0.8742),
('deandre-carter-wr',1,1,1,1,1,0.8714),
('ameer-abdullah-rb',1,1,1,1,1,0.877),
('marcus-mariota-qb',1,1,1,1,1,0.8786),
('austin-hooper-te',1,1,1,1,1,0.8714),
('kalif-raymond-wr',1,1,1,1,1,0.85),
('demarcus-robinson-wr',1,1,1,1,1,0.8598),
('carson-wentz-qb',1,1,1,1,1,0.85),
('laquon-treadwell-wr',1,1,1,1,1,0.85),
('mo-alie-cox-te',1,1,1,1,1,0.85),
('johnny-mundt-te',1,1,1,1,1,0.8622),
('kendrick-bourne-wr',1,1,1,1,1,0.8794),
('tim-patrick-wr',1,1,1,1,1,0.8602),
('patrick-ricard-rb',1,1,1,1,1,0.8666),
('pharaoh-brown-te',1,1,1,1,1,0.8538),
('samaje-perine-rb',2,1,1,1,1,0.867),
('james-conner-rb',1,1,1,1,1,0.85),
('mack-hollins-wr',1,1,1,1,1,0.8758),
('eric-saubert-te',1,1,1,1,1,0.8666),
('austin-ekeler-rb',1,1,1,1,1,0.8738),
('robert-tonyan-te',1,1,1,1,1,0.8782),
('jonnu-smith-te',1,1,1,1,1,0.8634),
('mitchell-trubisky-qb',1,1,1,1,1,0.85),
('david-njoku-te',1,1,1,1,1,0.8662),
('cooper-kupp-wr',1,1,1,1,1,0.8602),
('chris-godwin-jr-wr',1,1,1,1,1,0.85),
('joshua-dobbs-qb',1,1,1,1,1,0.8678),
('jeremy-mcnichols-rb',1,1,1,1,1,0.8778),
('tyler-conklin-te',1,1,1,1,1,0.85),
('courtland-sutton-wr',1,1,1,1,1,0.863),
('ian-thomas-te',1,1,1,1,1,0.8702),
('braxton-berrios-wr',1,1,1,1,1,0.8566),
('kyle-allen-qb',1,1,1,1,1,0.8762),
('tanner-hudson-te',1,1,1,1,1,0.8658),
('mason-rudolph-qb',1,1,1,1,1,0.85),
('christian-kirk-wr',1,1,1,1,1,0.8794),
('durham-smythe-te',1,1,1,1,1,0.8542),
('calvin-ridley-wr',1,1,1,1,1,0.85),
('andrew-beck-rb',1,1,1,1,1,0.85),
('jakobi-meyers-wr',1,1,1,1,1,0.8722),
('foster-moreau-te',1,1,1,1,1,0.8658),
('ashton-dulin-wr',1,1,1,1,1,0.8574),
('stephen-carlson-te',1,1,1,1,1,0.8622),
('d-j-montgomery-wr',1,1,1,1,1,0.8666),
('alec-ingold-rb',1,1,1,1,1,0.8662),
('olamide-zaccheaus-wr',1,1,1,1,1,0.85),
('josh-oliver-te',1,1,1,1,1,0.8506),
('devin-singletary-rb',1,1,1,1,1,0.85),
('jarrett-stidham-qb',1,1,1,1,1,0.8514),
('easton-stick-qb',1,1,1,1,1,0.877),
('gardner-minshew-qb',1,1,1,1,1,0.8594),
('lil-jordan-humphrey-wr',1,1,1,1,1,0.85),
('greg-dortch-wr',1,1,1,1,1,0.8666),
('ty-johnson-rb',1,1,1,1,1,0.8598),
('tom-kennedy-wr',1,1,1,1,1,0.85),
('travis-homer-rb',1,1,1,1,1,0.8506),
('drew-sample-te',1,1,1,1,1,0.8542),
('noah-fant-te',1,1,1,1,1,0.853),
('gunner-olszewski-wr',1,1,1,1,1,0.8654),
('david-montgomery-rb',1,1,1,1,1,0.8614),
('dawson-knox-te',1,1,1,1,1,0.85),
('cody-white-wr',1,1,1,1,1,0.8594),
('salvon-ahmed-rb',1,1,1,1,1,0.8502),
('rico-dowdle-rb',1,1,1,1,1,0.8774),
('j-k-dobbins-rb',1,1,1,1,1,0.861),
('nick-westbrook-ikhine-wr',1,1,1,1,1,0.85),
('reggie-gilliam-rb',1,1,1,1,1,0.857),
('tua-tagovailoa-qb',1,1,1,1,1,0.8758),
('colby-parkinson-te',1,1,1,1,1,0.8722),
('jauan-jennings-wr',1,1,1,1,1,0.85),
('aj-dillon-rb',1,1,1,1,1,0.8526),
('quez-watkins-wr',1,1,1,1,1,0.879),
('cole-kmet-te',1,1,1,1,1,0.8518),
('darnell-mooney-wr',1,1,1,1,1,0.865),
('devin-duvernay-wr',1,1,1,1,1,0.8514),
('jerry-jeudy-wr',1,1,1,1,1,0.85),
('van-jefferson-wr',1,1,1,1,1,0.8514),
('adam-trautman-te',1,1,1,1,1,0.8618),
('deejay-dallas-rb',1,1,1,1,1,0.8642),
('charlie-woerner-te',1,1,1,1,1,0.8726),
('chris-blair-wr',1,1,1,1,1,0.85),
('rashod-bateman-wr',1,1,1,1,1,0.8626),
('brevin-jordan-te',1,1,1,1,1,0.8746),
('quintin-morris-te',1,1,1,1,1,0.85),
('jaylen-waddle-wr',1,1,1,1,1,0.8714),
('dyami-brown-wr',1,1,1,1,1,0.8582),
('john-bates-te',1,1,1,1,1,0.8766),
('tylan-wallace-wr',1,1,1,1,1,0.8666),
('noah-gray-te',1,1,1,1,1,0.8638),
('simi-fehoko-wr',1,1,1,1,1,0.85),
('shane-buechele-qb',1,1,1,1,1,0.85),
('adam-prentice-rb',1,1,1,1,1,0.8598),
('brock-wright-te',1,1,1,1,1,0.8718),
('feleipe-franks-te',1,1,1,1,1,0.85),
('kene-nwangwu-rb',1,1,1,1,1,0.85),
('tutu-atwell-wr',1,1,1,1,1,0.8786),
('ben-skowronek-wr',1,1,1,1,1,0.8506),
('kylen-granson-te',1,1,1,1,1,0.8686),
('sam-ehlinger-qb',1,1,1,1,1,0.857),
('luke-farrell-te',1,1,1,1,1,0.8542),
('davis-mills-qb',1,1,1,1,1,0.8714),
('khalil-herbert-rb',1,1,1,1,1,0.8642),
('justin-fields-qb',1,1,1,1,1,0.861),
('mac-jones-qb',1,1,1,1,1,0.8618),
('elijah-moore-wr',1,1,1,1,1,0.865),
('trey-sermon-rb',1,1,1,1,1,0.861),
('josh-palmer-wr',1,1,1,1,1,0.85),
('hunter-long-te',1,1,1,1,1,0.8554),
('trey-lance-qb',1,1,1,1,1,0.8714),
('zach-wilson-qb',1,1,1,1,1,0.8722),
('nikola-kalinic-te',1,1,1,1,1,0.8658),
('sam-howell-qb',1,1,1,1,1,0.8578),
('cole-turner-te',1,1,1,1,1,0.8766),
('tyler-badie-rb',1,1,1,1,1,0.8654),
('grant-calcaterra-te',1,1,1,1,1,0.85),
('bo-melton-wr',1,1,1,1,1,0.8698),
('dareke-young-wr',1,1,1,1,1,0.8746),
('tyler-goodson-rb',1,1,1,1,1,0.85),
('britain-covey-wr',1,1,1,1,1,0.85),
('irvin-charles-wr',1,1,1,1,1,0.8578),
('bam-knight-rb',1,1,1,1,1,0.8614),
('isiah-pacheco-rb',1,1,1,1,1,0.8726),
('ty-chandler-rb',1,1,1,1,1,0.85),
('teagan-quitoriano-te',1,1,1,1,1,0.8554),
('james-mitchell-te',1,1,1,1,1,0.8586),
('jalen-nailor-wr',1,1,1,1,1,0.8678),
('andrew-ogletree-te',1,1,1,1,1,0.8722),
('connor-heyward-rb',1,1,1,1,1,0.853),
('ko-kieft-te',1,1,1,1,1,0.8722),
('nick-muse-te',1,1,1,1,1,0.8666),
('skylar-thompson-qb',1,1,1,1,1,0.85),
('brittain-brown-rb',1,1,1,1,1,0.85),
('jashaun-corbin-rb',1,1,1,1,1,0.8774),
('tay-martin-wr',1,1,1,1,1,0.8638),
('jordan-mason-rb',1,1,1,1,1,0.8638),
('rashid-shaheed-wr',1,1,1,1,1,0.8726),
('ronnie-rivers-rb',1,1,1,1,1,0.863),
('malik-davis-rb',1,1,1,1,1,0.85),
('julius-chestnut-rb',1,1,1,1,1,0.8522),
('john-metchie-iii-wr',1,1,1,1,1,0.8786),
('jalen-tolbert-wr',1,1,1,1,1,0.85),
('jahan-dotson-wr',1,1,1,1,1,0.8614),
('treylon-burks-wr',1,1,1,1,1,0.863),
('brian-robinson-rb',1,1,1,1,1,0.85),
('jelani-woods-te',1,1,1,1,1,0.8602),
('kavontae-turpin-wr',1,1,1,1,1,0.8766),
('jeremy-ruckert-te',1,1,1,1,1,0.8766),
('romeo-doubs-wr',1,1,1,1,1,0.8686),
('calvin-austin-iii-wr',1,1,1,1,1,0.865),
('charlie-kolar-te',1,1,1,1,1,0.85),
('skyy-moore-wr',1,1,1,1,1,0.8646),
('kenny-pickett-qb',1,1,1,1,1,0.8662),
('tyquan-thornton-wr',1,1,1,1,1,0.8594),
('daniel-bellinger-te',1,1,1,1,1,0.8626),
('xavier-smith-wr',1,1,1,1,1,0.8594),
('dontayvion-wicks-wr',1,1,1,1,1,0.8702),
('will-mallory-te',1,1,1,1,1,0.8666),
('evan-hull-rb',1,1,1,1,1,0.85),
('tanner-mckee-qb',1,1,1,1,1,0.857),
('lew-nichols-iii-rb',1,1,1,1,1,0.8514),
('tyson-bagent-qb',1,1,1,1,1,0.8674),
('zavier-scott-rb',1,1,1,1,1,0.8762),
('keaton-mitchell-rb',1,1,1,1,1,0.857),
('tommy-devito-qb',1,1,1,1,1,0.855),
('brady-russell-rb',1,1,1,1,1,0.8614),
('ben-vansumeren-rb',1,1,1,1,1,0.8582),
('xavier-gipson-wr',1,1,1,1,1,0.8726),
('nikko-remigio-wr',1,1,1,1,1,0.85),
('quentin-johnston-wr',1,1,1,1,1,0.8554),
('luke-schoonmaker-te',1,1,1,1,1,0.8578),
('tank-bigsby-rb',1,1,1,1,1,0.85),
('cameron-latu-te',1,1,1,1,1,0.865),
('derius-davis-wr',1,1,1,1,1,0.8794),
('aidan-o-connell-qb',1,1,1,1,1,0.8594),
('josh-whyle-te',1,1,1,1,1,0.8722),
('kayshon-boutte-wr',1,1,1,1,1,0.869),
('chris-rodriguez-jr-rb',1,1,1,1,1,0.8594),
('scott-matlock-rb',1,1,1,1,1,0.8594),
('xavier-hutchinson-wr',1,1,1,1,1,0.8786),
('andrei-iosivas-wr',1,1,1,1,1,0.85),
('jalen-brooks-wr',1,1,1,1,1,0.8606),
('brayden-willis-te',1,1,1,1,1,0.8574),
('tyrell-shavers-wr',1,1,1,1,1,0.861),
('chris-brooks-rb',1,1,1,1,1,0.85),
('emari-demercado-rb',1,1,1,1,1,0.8538),
('blake-whiteheart-te',1,1,1,1,1,0.8674),
('julian-hill-te',1,1,1,1,1,0.8578),
('jared-wayne-wr',1,1,1,1,1,0.8606),
('princeton-fant-te',1,1,1,1,1,0.8622),
('hunter-luepke-rb',1,1,1,1,1,0.8522),
('jake-bobo-wr',1,1,1,1,1,0.85),
('nate-adkins-te',1,1,1,1,1,0.8746),
('jaleel-mclaughlin-rb',1,1,1,1,1,0.85),
('mitchell-tinsley-wr',1,1,1,1,1,0.8554),
('brycen-tremayne-wr',1,1,1,1,1,0.8534),
('jacob-saylors-rb',1,1,1,1,1,0.861),
('jalin-hyatt-wr',1,1,1,1,1,0.8742),
('sean-tucker-rb',1,1,1,1,1,0.8666),
('marvin-mims-jr-wr',1,1,1,1,1,0.871),
('tank-dell-wr',1,1,1,1,1,0.85),
('jordan-addison-wr',1,1,1,1,1,0.8662),
('roschon-johnson-rb',1,1,1,1,1,0.85),
('tyjae-spears-rb',1,1,1,1,1,0.85),
('elijah-higgins-te',1,1,1,1,1,0.877),
('payne-durham-te',1,1,1,1,1,0.8514),
('jonathan-mingo-wr',1,1,1,1,1,0.85),
('davis-allen-te',1,1,1,1,1,0.85),
('stetson-bennett-qb',1,1,1,1,1,0.85),
('luke-musgrave-te',1,1,1,1,1,0.85),
('jayden-reed-wr',1,1,1,1,1,0.8794),
('anthony-richardson-qb',1,1,1,1,1,0.85),
('johnny-wilson-wr',1,1,1,1,1,0.859),
('george-holani-rb',1,1,1,1,1,0.85),
('xavier-legette-wr',1,1,1,1,1,0.8646),
('jonathon-brooks-rb',1,1,1,1,1,0.8702),
('luke-mccaffrey-wr',1,1,1,1,1,0.8794),
('ja-tavion-sanders-te',1,1,1,1,1,0.8582),
('cade-stover-te',1,1,1,1,1,0.8742),
('isaac-guerendo-rb',1,1,1,1,1,0.85),
('sione-vaki-rb',1,1,1,1,1,0.8602),
('jacob-cowing-wr',1,1,1,1,1,0.8702),
('audric-estime-rb',1,1,1,1,1,0.8714),
('spencer-rattler-qb',1,1,1,1,1,0.8558),
('tyrone-tracy-jr-rb',1,1,1,1,1,0.8662),
('kimani-vidal-rb',1,1,1,1,1,0.8666),
('joe-milton-iii-qb',1,1,1,1,1,0.8622),
('dylan-laube-rb',1,1,1,1,1,0.85),
('isaiah-williams-wr',1,1,1,1,1,0.855),
('brevyn-spann-ford-te',1,1,1,1,1,0.855),
('kedon-slovis-qb',1,1,1,1,1,0.85),
('kameron-johnson-wr',1,1,1,1,1,0.8502),
('british-brooks-rb',1,1,1,1,1,0.877),
('mason-tipton-wr',1,1,1,1,1,0.85),
('cole-burgess-wr',1,1,1,1,1,0.8542),
('cam-grandy-te',1,1,1,1,1,0.8578),
('david-martin-robinson-te',1,1,1,1,1,0.85),
('colson-yankoff-te',1,1,1,1,1,0.85),
('jeshaun-jones-wr',1,1,1,1,1,0.8762),
('tip-reiman-te',1,1,1,1,1,0.85),
('roman-wilson-wr',1,1,1,1,1,0.8702),
('will-shipley-rb',1,1,1,1,1,0.8586),
('jordan-whittington-wr',1,1,1,1,1,0.85),
('devontez-walker-wr',1,1,1,1,1,0.8658),
('rasheen-ali-rb',1,1,1,1,1,0.85),
('isaiah-davis-rb',1,1,1,1,1,0.85),
('marshawn-lloyd-rb',1,1,1,1,1,0.873),
('erick-all-te',1,1,1,1,1,0.8606),
('anthony-gould-wr',1,1,1,1,1,0.851),
('jared-wiley-te',1,1,1,1,1,0.85),
('theo-johnson-te',1,1,1,1,1,0.8714),
('marvin-harrison-jr-wr',1,1,1,1,1,0.8766),
('jalen-mcmillan-wr',1,1,1,1,1,0.8526),
('troy-franklin-wr',1,1,1,1,1,0.8618),
('jaylen-wright-rb',1,1,1,1,1,0.8762),
('ray-davis-rb',1,1,1,1,1,0.8718),
('malik-washington-wr',1,1,1,1,1,0.871),
('adonai-mitchell-wr',1,1,1,1,1,0.857),
('brian-thomas-jr-wr',1,1,1,1,1,0.8614),
('xavier-worthy-wr',1,1,1,1,1,0.8598),
('keon-coleman-wr',1,1,1,1,1,0.8538),
('ben-sinnott-te',1,1,1,1,1,0.8738),
('ricky-pearsall-wr',1,1,1,1,1,0.8646),
('malachi-corley-wr',1,1,1,1,1,0.8562),
('trey-benson-rb',1,1,1,1,1,0.8766),
('thomas-yassmin-te',1,1,1,1,1,0.8722),
('savion-williams-wr',1,1,1,1,1,0.8626),
('kyle-mccord-qb',1,1,1,1,1,0.869),
('darius-cooper-wr',1,1,1,1,1,0.871),
('nick-kallerup-te',1,1,1,1,1,0.8674),
('brashard-smith-rb',1,1,1,1,1,0.8518),
('jake-briningstool-te',1,1,1,1,1,0.85),
('jimmy-holiday-wr',1,1,1,1,1,0.8522),
('jayden-higgins-wr',1,1,1,1,1,0.8614),
('kyle-williams-wr',1,1,1,1,1,0.8718),
('pat-bryant-wr',1,1,1,1,1,0.8702),
('jaylin-noel-wr',1,1,1,1,1,0.8566),
('kaleb-johnson-rb',1,1,1,1,1,0.85),
('tai-felton-wr',1,1,1,1,1,0.85),
('dylan-sampson-rb',1,1,1,1,1,0.8702),
('jaylin-lane-wr',1,1,1,1,1,0.8722),
('elic-ayomanor-wr',1,1,1,1,1,0.8762),
('jordan-watkins-wr',1,1,1,1,1,0.8686),
('jordan-james-rb',1,1,1,1,1,0.85),
('dj-giddens-rb',1,1,1,1,1,0.85),
('keandre-lambert-smith-wr',1,1,1,1,1,0.85),
('mitchell-evans-te',1,1,1,1,1,0.8746),
('oronde-gadsden-ii-te',1,1,1,1,1,0.8514),
('jackson-hawes-te',1,1,1,1,1,0.8626),
('will-howard-qb',1,1,1,1,1,0.8662),
('riley-leonard-qb',1,1,1,1,1,0.8778),
('tahj-brooks-rb',1,1,1,1,1,0.873),
('graham-mertz-qb',1,1,1,1,1,0.85),
('gavin-bartholomew-te',1,1,1,1,1,0.8722),
('thomas-fidone-ii-te',1,1,1,1,1,0.8526),
('quinn-ewers-qb',1,1,1,1,1,0.8506),
('tez-johnson-wr',1,1,1,1,1,0.85),
('lequint-allen-jr-rb',1,1,1,1,1,0.8602),
('caleb-lohner-te',1,1,1,1,1,0.8606),
('moliki-matavao-te',1,1,1,1,1,0.863),
('jahdae-walker-wr',1,1,1,1,1,0.8774),
('andrew-armstrong-wr',1,1,1,1,1,0.8618),
('keleki-latu-te',1,1,1,1,1,0.8662),
('anthony-tyus-iii-rb',1,1,1,1,1,0.8766),
('brady-cook-qb',1,1,1,1,1,0.8682),
('beaux-collins-wr',1,1,1,1,1,0.861),
('dj-uiagalelei-qb',1,1,1,1,1,0.8798),
('raheim-sanders-rb',1,1,1,1,1,0.879),
('max-brosmer-qb',1,1,1,1,1,0.8638),
('myles-price-wr',1,1,1,1,1,0.8534),
('ben-yurosek-te',1,1,1,1,1,0.8646),
('xavier-restrepo-wr',1,1,1,1,1,0.85),
('corey-kiner-rb',1,1,1,1,1,0.8714),
('efton-chism-iii-wr',1,1,1,1,1,0.8534),
('lan-larison-rb',1,1,1,1,1,0.85),
('dont-e-thornton-jr-wr',1,1,1,1,1,0.867),
('arian-smith-wr',1,1,1,1,1,0.85),
('jaydon-blue-rb',1,1,1,1,1,0.859),
('kurtis-rourke-qb',1,1,1,1,1,0.8502),
('konata-mumpfield-wr',1,1,1,1,1,0.8626),
('brennan-presley-wr',1,1,1,1,1,0.85),
('mark-redman-te',1,1,1,1,1,0.85),
('trevor-etienne-rb',1,1,1,1,1,0.8718),
('jalen-royals-wr',1,1,1,1,1,0.85),
('tory-horton-wr',1,1,1,1,1,0.85),
('robbie-ouzts-rb',1,1,1,1,1,0.8674),
('shedeur-sanders-qb',1,1,1,1,1,0.85),
('isaac-teslaa-wr',1,1,1,1,1,0.8618),
('jalen-milroe-qb',1,1,1,1,1,0.8582),
('dillon-gabriel-qb',1,1,1,1,1,0.8598),
('chimere-dike-wr',1,1,1,1,1,0.8758),
('travis-hunter-wr',1,1,1,1,1,0.8546),
('tre-harris-wr',1,1,1,1,1,0.8614),
('jack-bech-wr',1,1,1,1,1,0.8558),
('treveyon-henderson-rb',1,1,1,1,1,0.8742),
('terrance-ferguson-te',1,1,1,1,1,0.8702),
('elijah-arroyo-te',1,1,1,1,1,0.861),
('isaiah-bond-wr',1,1,1,1,1,0.8718),
('dohnte-meyers-wr',1,1,1,1,1,0.8506),
('carson-towt-te',1,1,1,1,1,0.85),
('makai-lemon-wr',1,1,1,1,1,0.85),
('ja-kobi-lane-wr',1,1,1,1,1,0.869),
('elijah-sarratt-wr',1,1,1,1,1,0.8782),
('mike-washington-jr-rb',1,1,1,1,1,0.8566),
('matthew-hibner-te',1,1,1,1,1,0.85),
('nicholas-singleton-rb',1,1,1,1,1,0.85),
('josh-cuevas-te',1,1,1,1,1,0.8702),
('adam-randall-rb',1,1,1,1,1,0.8594),
('cyrus-allen-wr',1,1,1,1,1,0.8722),
('cole-payton-qb',1,1,1,1,1,0.863),
('malik-benson-wr',1,1,1,1,1,0.8782),
('jaren-kanak-te',1,1,1,1,1,0.8534),
('garrett-nussmeier-qb',1,1,1,1,1,0.85),
('camden-brown-wr',1,1,1,1,1,0.853),
('j-michael-sturdivant-wr',1,1,1,1,1,0.8578),
('jeff-caldwell-wr',1,1,1,1,1,0.85),
('john-michael-gyllenborg-te',1,1,1,1,1,0.8598),
('jaydn-ott-rb',1,1,1,1,1,0.861),
('joe-fagnano-qb',1,1,1,1,1,0.85),
('jeremiyah-love-rb',1,1,1,1,1,0.8726),
('jordyn-tyson-wr',1,1,1,1,1,0.8606),
('de-zhaun-stribling-wr',1,1,1,1,1,0.85),
('antonio-williams-wr',1,1,1,1,1,0.85),
('oscar-delp-te',1,1,1,1,1,0.8614),
('malachi-fields-wr',1,1,1,1,1,0.859),
('zachariah-branch-wr',1,1,1,1,1,0.8614),
('chris-brazzell-ii-wr',1,1,1,1,1,0.8542),
('ted-hurst-iii-wr',1,1,1,1,1,0.8786),
('zavion-thomas-wr',1,1,1,1,1,0.8534),
('kaelon-black-rb',1,1,1,1,1,0.8618),
('cade-klubnik-qb',1,1,1,1,1,0.8718),
('bryce-lance-wr',1,1,1,1,1,0.8558),
('colbie-young-wr',1,1,1,1,1,0.8558),
('reggie-virgil-wr',1,1,1,1,1,0.8514),
('justin-joly-te',1,1,1,1,1,0.851),
('max-bredeson-rb',1,1,1,1,1,0.869),
('tanner-koziol-te',1,1,1,1,1,0.8606),
('joe-royer-te',1,1,1,1,1,0.8622),
('taylen-green-qb',1,1,1,1,1,0.8634),
('bauer-sharp-te',1,1,1,1,1,0.8518),
('kaytron-allen-rb',1,1,1,1,1,0.8654),
('barion-brown-wr',1,1,1,1,1,0.85),
('josh-cameron-wr',1,1,1,1,1,0.8726),
('demond-claiborne-rb',1,1,1,1,1,0.85),
('c-j-williams-wr',1,1,1,1,1,0.851),
('jack-endries-te',1,1,1,1,1,0.879),
('athan-kaliakmanis-qb',1,1,1,1,1,0.8518),
('behren-morton-qb',1,1,1,1,1,0.8782),
('seth-mcgowan-rb',1,1,1,1,1,0.8602),
('deion-burks-wr',1,1,1,1,1,0.8514),
('dallen-bentley-te',1,1,1,1,1,0.8682),
('haynes-king-qb',1,1,1,1,1,0.8642),
('hayden-large-te',1,1,1,1,1,0.8542),
('robert-henry-jr-rb',1,1,1,1,1,0.8666),
('jack-strand-qb',1,1,1,1,1,0.861),
('joey-aguilar-qb',1,1,1,1,1,0.8538),
('chip-trayanum-rb',1,1,1,1,1,0.877),
('jalon-daniels-qb',1,1,1,1,1,0.8618),
('malik-mcclain-wr',1,1,1,1,1,0.8622),
('myles-montgomery-rb',1,1,1,1,1,0.8538),
('cj-donaldson-rb',1,1,1,1,1,0.8718),
('harrison-wallace-iii-wr',1,1,1,1,1,0.8758),
('gregory-desrosiers-rb',1,1,1,1,1,0.85),
('kaden-wetjen-wr',1,1,1,1,1,0.9),
('jonah-coleman-rb',80,83,86,89,91,0.8682),
('omar-cooper-jr-wr',42,44,46,48,49,0.8902),
('carnell-tate-wr',24,24,25,26,27,0.8744),
('caleb-douglas-wr',9,10,10,10,11,0.8644),
('kc-concepcion-wr',5,5,5,5,5,0.876),
('fernando-mendoza-qb',3,3,3,3,3,0.8723),
('riley-nowakowski-rb',1,1,1,1,1,0.869),
('cj-daniels-wr',1,1,1,1,1,0.8506),
('matthew-caldwell-qb',1,1,1,1,1,0.8702),
('dean-connors-rb',1,1,1,1,1,0.8774),
('dj-herman-rb',1,1,1,1,1,0.8502),
('skyler-bell-wr',1,1,1,1,1,0.8542),
('kendrick-law-wr',1,1,1,1,1,0.8774),
('marlin-klein-te',1,1,1,1,1,0.8642),
('eli-stowers-te',1,1,1,1,1,0.8622),
('germie-bernard-wr',1,1,1,1,1,0.8734),
('eli-heidenreich-rb',1,1,1,1,1,0.8574),
('nate-boerkircher-te',1,1,1,1,1,0.8618),
('max-klare-te',1,1,1,1,1,0.8662),
('jadarian-price-rb',1,1,1,1,1,0.8794),
('will-kacmarek-te',1,1,1,1,1,0.8726),
('chris-bell-wr',1,1,1,1,1,0.85),
('kevin-coleman-jr-wr',1,1,1,1,1,0.8762),
('brenen-thompson-wr',1,1,1,1,1,0.8578),
('sam-roush-te',1,1,1,1,1,0.8726),
('carson-beck-qb',1,1,1,1,1,0.8578),
('drew-allar-qb',1,1,1,1,1,0.8562),
('ty-simpson-qb',1,1,1,1,1,0.8614),
('seydou-traore-te',1,1,1,1,1,0.8646)
on conflict (player_id) do update set b1=excluded.b1,b2=excluded.b2,b3=excluded.b3,b4=excluded.b4,b5=excluded.b5,flex=excluded.flex;
insert into tag_prices(pos,amount) values ('QB',202),('RB',221),('WR',232),('TE',168) on conflict (pos) do update set amount=excluded.amount;
