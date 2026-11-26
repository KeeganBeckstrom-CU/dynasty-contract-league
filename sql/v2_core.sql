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
