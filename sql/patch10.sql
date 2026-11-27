create table if not exists player_ref(
  espn_id text primary key, gsis_id text, nfl_id text, esb_id text, smart_id text, pfr_id text, pff_id text, otc_id text,
  sleeper_id text, yahoo_id text, fantasypros_id text, mfl_id text, ktc_id text, sportradar_id text,
  height int, weight int, college text, birth_date date, draft_year int, draft_round int, draft_pick int, draft_team text, rookie_season int,
  loaded_at timestamptz not null default now());
alter table player_ref enable row level security;
-- patch10: player profile card + nflverse bio and IDs
create or replace function player_card(p_league uuid, p_player text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare p players; yr int;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into p from players where id = p_player;
  if p.id is null then raise exception 'Player not found'; end if;
  select season into yr from leagues where id = p_league;
  return jsonb_build_object(
    -- every game we have for him, newest first, with the opponent and the NFL result
    'log', coalesce((select jsonb_agg(jsonb_build_object(
        'season', s.season, 'week', s.week, 'pts', s.pts, 'stats', s.stats,
        'opp', case when g.home = p.nfl_team then g.away when g.away = p.nfl_team then g.home else coalesce(case when g.home is null then null else g.home || '/' || g.away end, '') end,
        'at', g.away = p.nfl_team,
        'res', case when g.finalized or g.completed then
                 case when (g.home = p.nfl_team and g.home_score > g.away_score) or (g.away = p.nfl_team and g.away_score > g.home_score) then 'W'
                      when g.home_score = g.away_score then 'T' else 'L' end
                 || ' ' || greatest(g.home_score, g.away_score) || '-' || least(g.home_score, g.away_score) end)
        order by s.season desc, s.week desc)
      from player_week_stats s left join nfl_games g on g.event_id = s.event_id
      where s.player_id = p_player and s.season >= yr - 1), '[]'),
    -- where he ranks at his position by points per game
    'pos_rank', (select r from (select id, rank() over (order by ppg desc) r from players where pos = p.pos and coalesce(games, 0) > 0 and ppg is not null) x where x.id = p_player),
    'pos_rank_prev', (select r from (select id, rank() over (order by ppg_prev desc) r from players where pos = p.pos and coalesce(games_prev, 0) > 0 and ppg_prev is not null) x where x.id = p_player),
    -- his story in this league
    'events', coalesce((select jsonb_agg(to_jsonb(e) order by e.id desc) from
        (select * from league_events where league_id = p_league and player_id = p_player and kind in ('sign','extend','tag','release','walk','lowball','commish') order by id desc limit 25) e), '[]'),
    'traded', coalesce((select jsonb_agg(jsonb_build_object('at', t.created_at, 'from', t.proposer, 'to', t.receiver, 'id', t.id) order by t.created_at desc)
        from trades t where t.league_id = p_league and t.status = 'accepted' and (p_player = any(t.give_players) or p_player = any(t.get_players))), '[]'),
    -- nflverse bio and cross-site IDs (no photos)
    'bio', (select to_jsonb(r) - 'loaded_at' - 'espn_id' from player_ref r where r.espn_id = p.espn_id),
    -- weeks he started for his current team this season
    'starts', (select count(*) from lineups lu join contracts c on c.league_id = lu.league_id and c.player_id = lu.player_id and c.user_id = lu.user_id
               where lu.league_id = p_league and lu.player_id = p_player and lu.season = yr)
  );
end $$;
revoke all on function player_card(uuid, text) from public, anon;
grant execute on function player_card(uuid, text) to authenticated;
