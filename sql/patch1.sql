create or replace function finish_draft(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues; wk int;
begin
  select * into l from leagues where id = p_league;
  -- a league drafted mid-season starts with the next week that has not kicked off
  wk := coalesce((select min(week) from (select week, min(kickoff) k from nfl_games where season = l.season group by week) x where x.k > now()), l.start_week);
  update leagues set phase = 'season', pick_deadline = null,
    start_week = greatest(start_week, wk),
    reg_end = greatest(reg_end, least(17, greatest(start_week, wk) + 1))
  where id = p_league;
  perform make_schedule(p_league);
end $$;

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
  order by
    -- keep about 4% of the cap free for in-season pickups when possible
    (ask_price(lg, a.player_id, 3) <= lg.cap - team_cap_used(p_league, p_user)
        - lg.min_salary * (lg.roster_size - team_roster_count(p_league, p_user) - 1) - round(lg.cap * .04)) desc,
    (coalesce((select h.n from have h where h.pos = p.pos),0) < (select t.n from target t where t.pos = p.pos)) desc,
    a.b3 desc, p.ppg desc nulls last
  limit 1;
$$;

revoke all on function finish_draft(uuid), autopick_player(uuid,uuid) from public, anon, authenticated;
