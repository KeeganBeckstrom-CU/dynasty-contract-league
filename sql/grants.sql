-- read access for signed-in users (row-level security still limits rows); all writes go through functions
grant usage on schema public to authenticated;
grant select on profiles, leagues, league_members, players, contracts, dead_money, draft_picks, negotiations, lineups, nfl_games, trades, matchups, player_week_stats, tag_prices to authenticated;
revoke select on player_asks from authenticated, anon;
grant select (player_id, b1, b2, b3, b4, b5) on player_asks to authenticated;
revoke insert, update, delete, truncate on all tables in schema public from anon, authenticated;
